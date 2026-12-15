import ApplicationServices
import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

private func rect(_ x: Double, _ y: Double = 0, w: Double = 600, h: Double = 400) -> Rect {
    Rect(x: x, y: y, width: w, height: h)
}

/// A distinct AX element per window: the registry's reverse map is keyed on element equality, so
/// fixtures sharing one element would let a lookup bug pass.
private func element(_ seed: pid_t) -> AXWindow {
    AXWindow(AXUIElementCreateApplication(seed))
}

private func scanned(pid: pid_t, seed: pid_t, bundle: String, title: String,
                     frame: Rect) -> ScannedWindow {
    ScannedWindow(
        observed: ObservedWindow(pid: pid, bundleId: bundle, title: title, role: .standard,
                                 frame: frame, isMinimized: false),
        element: element(seed))
}

@MainActor private final class StubWindowSource: WindowSource {
    var targets: [ScanTarget] = []
    /// Accessory apps: reachable by pid, never offered by the sweep.
    var unswept: [ScanTarget] = []
    var windowsByPid: [pid_t: [ScannedWindow]] = [:]
    var entries: [WindowListEntry] = []

    private(set) var scanCounts: [pid_t: Int] = [:]
    private(set) var patience: [Bool] = []

    var holdsAnswers = false
    var pending: [(pid_t, @MainActor (ScanAnswer) -> Void)] = []

    private(set) var windowListCalls = 0

    func applications() -> [ScanTarget] { targets }

    func target(for pid: pid_t) -> ScanTarget? { (targets + unswept).first { $0.pid == pid } }

    func windows(of target: ScanTarget, patient: Bool,
                 then completion: @escaping @MainActor (ScanAnswer) -> Void) {
        scanCounts[target.pid, default: 0] += 1
        patience.append(patient)
        guard holdsAnswers else {
            completion(ScanAnswer(windows: windowsByPid[target.pid] ?? [], entries: entries))
            return
        }
        pending.append((target.pid, completion))
    }

    func windowList() -> [WindowListEntry] {
        windowListCalls += 1
        return entries
    }

    /// Each display's frame and visible frame, for the full-screen check.
    var screens: [Rect] = []
    func screenAreas() -> [Rect] { screens }

    func answerScan() {
        guard !pending.isEmpty else { return }
        let (pid, completion) = pending.removeFirst()
        completion(ScanAnswer(windows: windowsByPid[pid] ?? [], entries: entries))
    }
}

@MainActor private final class StubObservationSource: ObservationSource {
    private(set) var started = false
    private(set) var watchedApps: [pid_t] = []
    private(set) var watchedWindows: [(pid_t, [WindowId])] = []
    private(set) var unwatchedApps: [pid_t] = []
    private(set) var unwatchedWindows: [WindowId] = []
    private(set) var frameReads: [WindowId] = []

    /// `false` is an app that isn't ready to be observed yet.
    var watchSucceeds = true
    var holdsFrameReads = false
    var pendingReads: [(WindowId, @MainActor (FrameRead) -> Void)] = []
    var frames: [WindowId: Rect] = [:]
    var unansweredReads = 0
    var fullScreen: Set<WindowId> = []
    /// A window adopted already in full screen has an id nobody knows yet.
    var everythingFullScreen = false

    func isFullScreen(_ window: WindowId, then: @escaping @MainActor (Bool?) -> Void) {
        then(everythingFullScreen || fullScreen.contains(window))
    }

    func start(_ deliver: @escaping @MainActor (WorldObservation) -> Void) { started = true }

    func watch(app: ScanTarget, then: @escaping @MainActor (Bool) -> Void) {
        watchedApps.append(app.pid)
        then(watchSucceeds)
    }

    func watch(windows: [WindowId], of app: pid_t) {
        watchedWindows.append((app, windows.sorted()))
    }

    func unwatch(window: WindowId, of app: pid_t) { unwatchedWindows.append(window) }

    func unwatch(app: pid_t) { unwatchedApps.append(app) }

    func readFrame(of window: WindowId, then: @escaping @MainActor (FrameRead) -> Void) {
        frameReads.append(window)
        guard holdsFrameReads else {
            guard unansweredReads == 0 else {
                unansweredReads -= 1
                return then(.unanswered)
            }
            then(frames[window].map(FrameRead.frame) ?? .gone)
            return
        }
        pendingReads.append((window, then))
    }

    func answerRead(_ frame: Rect?) {
        answerRead(frame.map(FrameRead.frame) ?? .gone)
    }

    func answerRead(_ read: FrameRead) {
        guard !pendingReads.isEmpty else { return }
        let (_, completion) = pendingReads.removeFirst()
        completion(read)
    }

    private(set) var aliveProbes: [WindowId] = []
    var holdsProbes = false
    var pendingProbes: [(WindowId, @MainActor (Bool?) -> Void)] = []
    var dead: Set<WindowId> = []
    var unansweredProbes = 0

    func isAlive(_ window: WindowId, then: @escaping @MainActor (Bool?) -> Void) {
        aliveProbes.append(window)
        guard holdsProbes else {
            guard unansweredProbes == 0 else {
                unansweredProbes -= 1
                return then(nil)
            }
            then(!dead.contains(window))
            return
        }
        pendingProbes.append((window, then))
    }

    func answerProbe(_ alive: Bool?) {
        guard !pendingProbes.isEmpty else { return }
        let (_, completion) = pendingProbes.removeFirst()
        completion(alive)
    }

    private(set) var focusReads: [pid_t] = []
    var holdsFocusReads = false
    var pendingFocusReads: [(pid_t, @MainActor (FocusedWindowRead) -> Void)] = []
    var focused: [pid_t: FocusedWindowRead] = [:]

    func focusedWindow(of app: pid_t, then: @escaping @MainActor (FocusedWindowRead) -> Void) {
        focusReads.append(app)
        guard holdsFocusReads else {
            then(focused[app] ?? .unreadable)
            return
        }
        pendingFocusReads.append((app, then))
    }

    func answerFocusRead(_ read: FocusedWindowRead) {
        guard !pendingFocusReads.isEmpty else { return }
        let (_, completion) = pendingFocusReads.removeFirst()
        completion(read)
    }
}

@MainActor private final class ManualScheduler: DelayScheduler {
    private(set) var delays: [TimeInterval] = []
    private var work: [(delay: TimeInterval, run: @MainActor () -> Void)] = []

    func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        delays.append(seconds)
        self.work.append((seconds, work))
    }

    var pending: Int { work.count }

    /// Work scheduled by this work stays pending, so a retry chain advances one link per call.
    @discardableResult
    func fire() -> Int {
        let due = work
        work.removeAll()
        for item in due { item.run() }
        return due.count
    }

    /// With no clock, `fire()` can't tell two deadlines apart, and a settle holds two at once: a short
    /// wait for quiet and a long backstop.
    @discardableResult
    func fire(after seconds: TimeInterval) -> Int {
        let due = work.filter { $0.delay == seconds }
        work.removeAll { $0.delay == seconds }
        for item in due { item.run() }
        return due.count
    }
}

/// Not a `ManualScheduler`: a repeating tick drained by `fire()` would never let a retry chain end.
@MainActor private final class ManualHeartbeat: Heartbeat {
    private(set) var interval: TimeInterval?
    private(set) var stopped = false
    private var tick: (@MainActor () -> Void)?

    func start(every seconds: TimeInterval, _ tick: @escaping @MainActor () -> Void) {
        interval = seconds
        self.tick = tick
    }

    func stop() {
        stopped = true
        tick = nil
    }

    var isRunning: Bool { tick != nil }

    func beat() { tick?() }
}

/// Somewhere for an ordering assertion to write from inside a `@Sendable` sink closure.
@MainActor private final class OrderProbe {
    var watchedAtFirstCreate: Int?
}

@MainActor private final class StackCounter {
    var changes = 0
}

// The world under test

/// The fixture, named `LiveWorld` rather than `World` so it can't shadow `EmiraCore.World`.
@MainActor private struct LiveWorld {
    let source: StubObservationSource
    let windows: StubWindowSource
    let registry: WindowRegistry
    let scheduler: ManualScheduler
    let recorder: Recorder
    let intent: FocusIntent
    /// Apart from `scheduler`, so a test can expire a focus request without firing scan retries.
    let intentClock: ManualScheduler
    let heartbeat: ManualHeartbeat
    /// The executor's half of the echo record, which a test marks by hand.
    let writes: FrameWrites
    let watcher: WorldWatcher

    /// Two apps: Ghostty with one window, TextEdit with two. Everything bindable.
    init() {
        source = StubObservationSource()
        windows = StubWindowSource()
        registry = WindowRegistry()
        scheduler = ManualScheduler()
        recorder = Recorder()
        intentClock = ManualScheduler()
        heartbeat = ManualHeartbeat()
        intent = FocusIntent(scheduler: intentClock)
        writes = FrameWrites()
        windows.targets = [ScanTarget(pid: 100, bundleId: "com.mitchellh.ghostty"),
                           ScanTarget(pid: 200, bundleId: "com.apple.TextEdit")]
        windows.windowsByPid = [
            100: [scanned(pid: 100, seed: 1, bundle: "com.mitchellh.ghostty", title: "term",
                          frame: rect(0))],
            200: [scanned(pid: 200, seed: 2, bundle: "com.apple.TextEdit", title: "one",
                          frame: rect(700)),
                  scanned(pid: 200, seed: 3, bundle: "com.apple.TextEdit", title: "two",
                          frame: rect(1400))],
        ]
        // Front to back, as `CGWindowListCopyWindowInfo` answers, so "term" is in front and a scan
        // announces it last.
        windows.entries = [WindowListEntry(number: 1, pid: 100, frame: rect(0)),
                           WindowListEntry(number: 2, pid: 200, frame: rect(700)),
                           WindowListEntry(number: 3, pid: 200, frame: rect(1400))]
        watcher = WorldWatcher(
            source: source,
            enumerator: AXEnumerator(source: windows, registry: registry),
            registry: registry,
            scheduler: scheduler,
            intent: intent,
            writes: writes,
            sink: recorder.sink,
            heartbeat: heartbeat)
    }

    var created: [WindowSnapshot] {
        recorder.events.compactMap { if case .windowCreated(let s) = $0 { return s } else { return nil } }
    }

    func id(titled title: String) -> WindowId? {
        created.first { $0.title == title }?.id
    }
}

@Suite @MainActor struct WorldWatcherBurstTests {

    @Test func aSecondNotificationDuringAScanIsCoalescedIntoOneRepeatScan() {
        let world = LiveWorld()
        world.watcher.start()
        world.windows.holdsAnswers = true
        let before = world.windows.scanCounts[100] ?? 0

        for _ in 0..<4 { world.watcher.handle(.windowAppeared(100)) }
        #expect(world.windows.scanCounts[100] == before + 1, "only one scan is in flight")
        #expect(world.windows.pending.count == 1)

        world.windows.answerScan()
        #expect(world.windows.scanCounts[100] == before + 2)
        #expect(world.windows.pending.count == 1)

        world.windows.answerScan()
        #expect(world.windows.scanCounts[100] == before + 2, "and then it settles")
        #expect(world.windows.pending.isEmpty)
    }

    @Test func aWindowTheWindowListKnowsAndAXDoesNotIsAskedAboutAgain() {
        let world = LiveWorld()
        world.watcher.start()
        world.scheduler.fire()   // drain anything the boot scan scheduled

        // The window server has it and AX doesn't yet, so there's no `unbound` entry and only
        // `unclaimed` can notice it.
        world.windows.entries.append(
            WindowListEntry(number: 9, pid: 100, frame: rect(2100), isOnScreen: true))
        world.watcher.handle(.windowAppeared(100))
        #expect(world.created.map(\.title) == ["two", "one", "term"], "nothing invented")
        #expect(world.scheduler.pending == 1, "a retry is scheduled")

        world.windows.windowsByPid[100]?.append(
            scanned(pid: 100, seed: 9, bundle: "com.mitchellh.ghostty", title: "new", frame: rect(2100)))
        world.scheduler.fire()

        #expect(world.created.map(\.title) == ["two", "one", "term", "new"])
        #expect(world.registry.count == 4)
    }

    @Test func aKnownWindowIsReOfferedForWatchingSoAFailedRegistrationGetsAnotherChance() {
        // `watch(windows:of:)` is idempotent, and a silently failed registration means no destroy
        // notification: a column that outlives its window.
        let world = LiveWorld()
        world.watcher.start()
        let term = world.id(titled: "term")

        world.watcher.handle(.windowAppeared(100))

        let offers = world.source.watchedWindows.filter { $0.0 == 100 }
        #expect(offers.count == 2, "boot, then the re-scan")
        #expect(offers.last?.1 == [term].compactMap { $0 })
    }
}

@Suite @MainActor struct WorldWatcherAdoptionTests {

    /// An announcement goes to the planes before the scan it starts: the window reaches the glass long
    /// before any scan can name it.
    @Test func anAnnouncedWindowIsFannedOutAtOnce() {
        let world = LiveWorld()
        world.watcher.start()
        var announced = 0
        world.watcher.onWindowAnnounced = { announced += 1 }

        world.watcher.handle(.windowAppeared(100))
        #expect(announced == 1)
    }

    @Test func bootAnnouncesEveryWindowAndWatchesEveryAppAndWindow() {
        let world = LiveWorld()

        world.watcher.start()

        #expect(world.source.started)
        // Back to front: the boot scan adopts along the window list reversed, so the desktop's own
        // stacking is what `World.focusedAt` ends up describing.
        #expect(world.created.map(\.title) == ["two", "one", "term"])
        #expect(world.source.watchedApps.sorted() == [100, 200])
        // AX delivers destroyed/moved/resized/miniaturized only for registrations made against the
        // window element, so they are registered per app.
        let byApp = Dictionary(uniqueKeysWithValues: world.source.watchedWindows.map { ($0.0, $0.1) })
        #expect(byApp[100]?.count == 1)
        #expect(byApp[200]?.count == 2)
        #expect(world.registry.count == 3)
    }

    @Test func aWindowIsWatchedBeforeItIsAnnounced() {
        // Announcing pumps the reducer synchronously and moves the window, so registering second would
        // leave it unwatched through its own placement.
        let world = LiveWorld()
        let probe = OrderProbe()
        let source = world.source
        let watcher = WorldWatcher(
            source: source,
            enumerator: AXEnumerator(source: world.windows, registry: world.registry),
            registry: world.registry,
            scheduler: world.scheduler,
            intent: world.intent,
            sink: EventSink { [weak probe] event in
                guard case .windowCreated = event, probe?.watchedAtFirstCreate == nil else { return }
                probe?.watchedAtFirstCreate = source.watchedWindows.count
            })

        watcher.start()

        #expect(probe.watchedAtFirstCreate == 2)   // both apps' windows registered already
    }

    @Test func aWindowAppearingInAKnownAppAnnouncesOnlyTheNewOne() {
        // `AXWindowCreated` names only the app, and announcing all of TextEdit's windows would leave
        // focus on whichever sorted last.
        let world = LiveWorld()
        world.watcher.start()
        let beforeCount = world.recorder.events.count

        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three",
                    frame: rect(2100)))
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))

        world.watcher.handle(.windowAppeared(200))

        let fresh = world.recorder.events.dropFirst(beforeCount)
        #expect(fresh.count == 1)
        #expect(world.created.map(\.title) == ["two", "one", "term", "three"])
        #expect(world.registry.count == 4)
    }

    @Test func theBootScanSaysItsWindowsWereAlreadyOpenAndALaterScanDoesNot() {
        let world = LiveWorld()
        world.watcher.start()
        #expect(world.created.map(\.wasAlreadyOpen) == [true, true, true])

        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three",
                    frame: rect(2100)))
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))
        world.watcher.handle(.windowAppeared(200))

        #expect(world.created.last?.title == "three")
        #expect(world.created.last?.wasAlreadyOpen == false)
    }

    @Test func aWindowAppearingInAnAppWeDoNotTrackIsSilence() {
        // An accessory process, or an app that quit between the notification and here.
        let world = LiveWorld()
        world.watcher.start()
        let before = world.recorder.events.count

        world.watcher.handle(.windowAppeared(999))

        #expect(world.recorder.events.count == before)
    }

    @Test func aLaunchedAppIsBothWatchedAndScanned() {
        // `watch` is how we hear about the app's future windows; the scan finds the ones a relaunched
        // app came back with already open.
        let world = LiveWorld()
        world.watcher.start()
        world.windows.windowsByPid[300] = [
            scanned(pid: 300, seed: 5, bundle: "com.apple.Safari", title: "web", frame: rect(2100)),
        ]
        world.windows.entries.append(WindowListEntry(number: 5, pid: 300, frame: rect(2100)))

        world.watcher.handle(.appLaunched(ScanTarget(pid: 300, bundleId: "com.apple.Safari")))

        #expect(world.source.watchedApps.contains(300))
        #expect(world.created.map(\.title) == ["two", "one", "term", "web"])
    }
}

// The two "asked too early" races

@Suite @MainActor struct WorldWatcherRetryTests {

    @Test func aWindowTheWindowListDoesNotKnowYetIsRetriedRatherThanLost() {
        // AX announces a window before `CGWindowListCopyWindowInfo` lists it.
        let world = LiveWorld()
        world.windows.entries.removeAll { $0.number == 3 }   // "two" is not listed yet

        world.watcher.start()
        #expect(world.created.map(\.title) == ["one", "term"])
        #expect(world.scheduler.pending == 1)
        #expect(world.scheduler.delays == [WorldWatcher.rescanDelay])

        world.windows.entries.append(WindowListEntry(number: 3, pid: 200, frame: rect(1400)))
        world.scheduler.fire()

        #expect(world.created.map(\.title) == ["one", "term", "two"])
        #expect(world.scheduler.pending == 0)
    }

    @Test func aBootWindowThatNeededTheRetryIsStillAWindowWeFoundAlreadyOpen() {
        let world = LiveWorld()
        let two = world.windows.windowsByPid[200]!.removeLast()   // AX does not describe "two" yet

        world.watcher.start()
        world.windows.windowsByPid[200]!.append(two)
        world.scheduler.fire()

        #expect(world.created.map(\.title) == ["one", "term", "two"])
        #expect(world.created.map(\.wasAlreadyOpen) == [true, true, true])
    }

    @Test func theRetryIsBoundedRatherThanARepeatingScanOfTheUsersDesktop() {
        let world = LiveWorld()
        world.windows.entries.removeAll { $0.number == 3 }

        world.watcher.start()
        var rounds = 0
        while world.scheduler.fire() > 0 { rounds += 1 }

        #expect(rounds == WorldWatcher.maxScanAttempts - 1)
        #expect(world.created.map(\.title) == ["one", "term"])
    }

    /// A call that always outlasts the bound is never answered by asking again at it, so the attempt
    /// the race has not been won by waits. One only: it holds the lane with the app's writes behind it.
    @Test func onlyTheLastAttemptOfAScanWaits() {
        let world = LiveWorld()
        world.windows.targets.removeAll { $0.pid == 100 }
        world.windows.entries.removeAll { $0.number == 3 }

        world.watcher.start()
        while world.scheduler.fire() > 0 {}

        #expect(world.windows.patience == [false, false, true])
    }

    /// A retry landing while a scan is out is still that race, and spends the budget. Replayed as a
    /// request it starts over, so an app slow to register and to describe itself is scanned for good.
    @Test func aRetryMetByAScanStillOutKeepsItsPlaceInTheBudget() {
        let world = LiveWorld()
        world.windows.targets.removeAll { $0.pid == 100 }
        world.windows.entries.removeAll { $0.number == 3 }
        world.source.watchSucceeds = false
        world.windows.holdsAnswers = true

        world.watcher.start()
        var rounds = 0
        while rounds < 40 {
            while !world.windows.pending.isEmpty { world.windows.answerScan() }
            guard world.scheduler.fire() > 0 else { break }
            rounds += 1
        }

        #expect(rounds < 40, "it ends")
        #expect(world.windows.patience.last == true, "and it reaches the attempt that waits")
    }

    /// A request is owed the whole budget, whatever a retry beside it had spent.
    @Test func aRequestMetByAScanStillOutStartsOver() {
        let world = LiveWorld()
        world.windows.targets.removeAll { $0.pid == 100 }
        world.windows.entries.removeAll { $0.number == 3 }
        world.source.watchSucceeds = false             // two retries at each step, the scan's and the watch's
        world.watcher.start()
        world.scheduler.fire()
        world.windows.holdsAnswers = true
        world.scheduler.fire()                         // the last attempt held out, and a retry waiting on it
        world.watcher.handle(.windowAppeared(200))     // and then a fresh request
        let scans = world.windows.patience.count

        world.windows.answerScan()

        #expect(world.windows.patience.count == scans + 1)
        #expect(world.windows.patience.last == false, "from the start of the budget, not its end")
    }

    @Test func aRetryOnlyRevisitsTheAppsTheScanCovered() {
        // Re-asking `source.applications()` would make a one-app retry a scan of every app.
        let world = LiveWorld()
        world.watcher.start()
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three",
                    frame: rect(2100)))
        // Deliberately not listed, so the scan leaves it unbound and schedules a retry.

        world.watcher.handle(.windowAppeared(200))
        #expect(world.scheduler.pending == 1)

        // Ghostty gains a window in the meantime. The retry is TextEdit's, so it must not see it.
        world.windows.windowsByPid[100]?.append(
            scanned(pid: 100, seed: 6, bundle: "com.mitchellh.ghostty", title: "term2",
                    frame: rect(2800)))
        world.windows.entries.append(WindowListEntry(number: 6, pid: 100, frame: rect(2800)))
        world.scheduler.fire()

        #expect(world.created.map(\.title) == ["two", "one", "term"])
    }

    @Test func anAppThatIsNotReadyToBeObservedIsRetriedRatherThanGoingDeaf() {
        // A just-launched app answers AX with `.cannotComplete`.
        let world = LiveWorld()
        world.source.watchSucceeds = false

        world.watcher.start()
        #expect(world.source.watchedApps.sorted() == [100, 200])
        #expect(world.scheduler.pending == 2)               // one retry per app that refused

        world.source.watchSucceeds = true
        world.scheduler.fire()

        #expect(world.source.watchedApps.count == 4)        // both asked again
        #expect(world.scheduler.pending == 0)
    }

    @Test func aSecondScanArrivingMidRegistrationDoesNotWatchTheSameAppTwice() {
        let world = LiveWorld()
        world.watcher.start()
        #expect(world.source.watchedApps.sorted() == [100, 200])

        world.watcher.handle(.windowAppeared(200))
        world.watcher.handle(.windowAppeared(200))

        #expect(world.source.watchedApps.sorted() == [100, 200])
    }
}

// Frame reads (the coalescer)

@Suite @MainActor struct WorldWatcherFrameTests {

    @Test func aMoveStormCollapsesToOneReadInFlightAndOneMoreAfterIt() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "term"))
        world.source.holdsFrameReads = true

        for _ in 0..<20 { world.watcher.handle(.windowMoved(id)) }
        #expect(world.source.frameReads.count == 1)

        world.source.answerRead(rect(40, 40))
        #expect(world.source.frameReads.count == 2)         // exactly one catch-up read
        world.source.answerRead(rect(80, 80))
        #expect(world.source.frameReads.count == 2)         // and then quiet

        let frames = world.recorder.events.compactMap {
            if case .windowFrameChanged(_, let r) = $0 { return r } else { return nil }
        }
        #expect(frames == [rect(40, 40), rect(80, 80)])
    }

    @Test func aReadThatComesBackEmptyIsNotReportedAsAFrameChange() {
        // The window closed mid-drag; `windowVanished` is what reports that.
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "term"))
        let before = world.recorder.events.count

        world.watcher.handle(.windowMoved(id))

        #expect(world.source.frameReads == [id])
        #expect(world.recorder.events.count == before)
    }

    @Test func aMoveReportedWhileOurWriteIsOutCostsNoRead() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "term"))
        world.scheduler.fire()                              // drain the boot scan's retries
        world.writes.begin([id])

        world.watcher.handle(.windowMoved(id))
        #expect(world.source.frameReads.isEmpty)
        #expect(world.scheduler.fire(after: WorldWatcher.stillnessQuiet) == 0, "no stillness wait either")

        world.writes.end([id])
        world.watcher.handle(.windowMoved(id))
        #expect(world.source.frameReads == [id])
    }

    @Test func aMoveOfAWindowWeDoNotManageCostsNoRoundTrip() {
        let world = LiveWorld()
        world.watcher.start()

        world.watcher.handle(.windowMoved(WindowId(9_999)))

        #expect(world.source.frameReads.isEmpty)
    }
}

@Suite @MainActor struct WorldWatcherSettleTests {

    @Test func aReleaseIsNotReportedUntilTheFramesStopArriving() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()                              // drain the boot scan's retries
        world.source.holdsFrameReads = true
        let before = world.recorder.events.count

        world.watcher.handle(.mouseDown)
        world.watcher.handle(.windowMoved(id))              // a read goes out on the app's lane
        world.watcher.handle(.mouseUp)                      // …and the button comes up while it is out

        #expect(Array(world.recorder.events.dropFirst(before)) == [.dragBegan, .dragReleased],
                "the release is held, not dropped")

        world.source.answerRead(rect(0, 0, w: 620, h: 800))
        world.scheduler.fire(after: WorldWatcher.dragSettleQuiet)

        // The frame reaches the core before the release, since `adoptDraggedSize` reads `World`.
        #expect(Array(world.recorder.events.dropFirst(before)) == [
            .dragBegan,
            .dragReleased,
            .windowFrameChanged(id, rect(0, 0, w: 620, h: 800)),
            .dragEnded,
        ])
    }

    /// A drag's only frame report can arrive after the release, with nothing in flight or dirty at
    /// mouse-up.
    @Test func aReleaseWaitsEvenWhenNothingHasBeenReportedYet() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.frames[id] = rect(0, 0, w: 620, h: 800)
        let before = world.recorder.events.count

        world.watcher.handle(.mouseDown)
        world.watcher.handle(.mouseUp)                      // nothing in flight, nothing dirty
        #expect(Array(world.recorder.events.dropFirst(before)) == [.dragBegan, .dragReleased])

        world.watcher.handle(.windowMoved(id))              // the app reports, late

        #expect(Array(world.recorder.events.dropFirst(before)) == [
            .dragBegan, .dragReleased, .windowFrameChanged(id, rect(0, 0, w: 620, h: 800)),
        ], "the frame lands first")

        world.scheduler.fire(after: WorldWatcher.dragSettleQuiet)
        #expect(world.recorder.events.last == .dragEnded)
    }

    @Test func aWindowStillMovingKeepsPushingTheReleaseBack() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.holdsFrameReads = true

        world.watcher.handle(.mouseDown)
        world.watcher.handle(.mouseUp)

        // Three more reports, each landing after the wait it restarted would have expired.
        for step in 1...3 {
            world.watcher.handle(.windowMoved(id))
            // The wait expires with the read still out, and stands down.
            world.scheduler.fire(after: WorldWatcher.dragSettleQuiet)
            #expect(world.recorder.events.last != .dragEnded, "still moving at step \(step)")
            world.source.answerRead(rect(0, 0, w: Double(600 + step * 20), h: 800))
        }

        world.scheduler.fire(after: WorldWatcher.dragSettleQuiet)
        #expect(world.recorder.events.last == .dragEnded)
        let frames = world.recorder.events.compactMap {
            if case .windowFrameChanged(_, let r) = $0 { return r.width } else { return nil }
        }
        #expect(frames.suffix(3) == [620, 640, 660])
    }

    /// A window animating its own size never stops reporting, and would hold the core's drag latch
    /// open for good.
    @Test func theWaitIsCappedSoAWindowThatNeverSettlesStillReleases() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.holdsFrameReads = true

        world.watcher.handle(.mouseDown)
        world.watcher.handle(.mouseUp)
        #expect(world.scheduler.delays.suffix(2) == [WorldWatcher.dragSettleLimit,
                                                     WorldWatcher.dragSettleQuiet])

        world.watcher.handle(.windowMoved(id))
        world.scheduler.fire(after: WorldWatcher.dragSettleLimit)

        #expect(world.recorder.events.last == .dragEnded)
        #expect(!world.source.pendingReads.isEmpty, "closed with the read still unanswered")
    }

    /// A settle that a fresh press closes has already delivered its `dragEnded`, so the latch the core
    /// keeps is never armed twice over one release.
    @Test func aFreshPressClosesASettleThatIsStillOpen() throws {
        let world = LiveWorld()
        world.watcher.start()
        world.scheduler.fire()
        let before = world.recorder.events.count

        world.watcher.handle(.mouseDown)
        world.watcher.handle(.mouseUp)
        world.watcher.handle(.mouseDown)

        #expect(Array(world.recorder.events.dropFirst(before))
            == [.dragBegan, .dragReleased, .dragEnded, .dragBegan])

        // …and the timers the closed settle left behind cannot close the one now open.
        world.scheduler.fire()
        #expect(Array(world.recorder.events.dropFirst(before))
            == [.dragBegan, .dragReleased, .dragEnded, .dragBegan])
    }

    /// An empty read reports no frame, but must still stop holding the release, or only the cap ends
    /// the drag.
    @Test func aReadThatAnswersEmptyStillLetsTheReleaseThrough() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.holdsFrameReads = true

        world.watcher.handle(.mouseDown)
        world.watcher.handle(.windowMoved(id))
        world.watcher.handle(.mouseUp)
        world.source.answerRead(nil)
        world.scheduler.fire(after: WorldWatcher.dragSettleQuiet)

        #expect(world.recorder.events.last == .dragEnded)
    }
}

@Suite @MainActor struct WorldWatcherStillnessTests {

    @Test func aWindowThatStopsMovingWithNoHandOnItIsAnnounced() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()                              // drain the boot scan's retries
        world.source.frames[id] = rect(40, 40)

        world.watcher.handle(.windowMoved(id))
        #expect(world.recorder.events.last == .windowFrameChanged(id, rect(40, 40)))

        world.scheduler.fire(after: WorldWatcher.stillnessQuiet)
        #expect(world.recorder.events.last == .windowSelfPlaced(id))
    }

    /// Told ahead of the read: an app can stop answering the moment it has moved, and the mask is cut
    /// from the window server, not from that read.
    @Test func aMoveNoWriteAnswersForIsTold() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        var told = 0
        world.watcher.onWindowMoved = { told += 1 }

        world.watcher.handle(.windowMoved(id))
        #expect(told == 1)

        world.writes.begin([id])
        world.watcher.handle(.windowMoved(id))
        #expect(told == 1, "that is the write's own echo, and the write is what is being watched")

        world.writes.end([id])
        world.watcher.handle(.windowMoved(id))
        #expect(told == 2, "a move after the landing is the app's, a write given up on included")
    }

    @Test func aReadTheAppDidNotAnswerIsAskedAgain() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.frames[id] = rect(40, 40)
        world.source.unansweredReads = 2

        world.watcher.handle(.windowMoved(id))
        #expect(world.source.frameReads == [id, id, id])
        #expect(world.recorder.events.last == .windowFrameChanged(id, rect(40, 40)))

        world.scheduler.fire(after: WorldWatcher.stillnessQuiet)
        #expect(world.recorder.events.last == .windowSelfPlaced(id))
    }

    /// A window announced as stopped would be answered from the frame `World` already holds.
    @Test func noAnswerIsNotStillness() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.unansweredReads = .max

        world.watcher.handle(.windowMoved(id))
        world.scheduler.fire(after: WorldWatcher.stillnessQuiet)

        #expect(world.source.frameReads.count == WorldWatcher.maxUnansweredAttempts)
        #expect(!world.recorder.events.contains(.windowSelfPlaced(id)))
    }

    /// An app can stall for longer than any budget of asks in a row.
    @Test func theHeartbeatAsksUntilTheAppAnswers() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.frames[id] = rect(40, 40)
        world.source.unansweredReads = WorldWatcher.maxUnansweredAttempts + 1

        world.watcher.handle(.windowMoved(id))
        let budget = world.source.frameReads.count
        world.heartbeat.beat()
        #expect(world.source.frameReads.count == budget + 1, "one a beat against a hung app, no more")
        #expect(!world.recorder.events.contains(.windowFrameChanged(id, rect(40, 40))))

        world.heartbeat.beat()
        #expect(world.recorder.events.contains(.windowFrameChanged(id, rect(40, 40))))

        let answered = world.source.frameReads.count
        world.heartbeat.beat()
        #expect(world.source.frameReads.count == answered, "and it stops when it is answered")
    }

    /// A write's read-back reports where the window stands, and a read landing inside the write would
    /// report a frame from the middle of it.
    @Test func aWriteGoingOutTakesTheQuestion() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.frames[id] = rect(40, 40)
        world.source.holdsFrameReads = true

        world.watcher.handle(.windowMoved(id))
        world.writes.begin([id])
        world.source.answerRead(.unanswered)
        #expect(world.source.pendingReads.isEmpty, "not asked again over the write")

        world.heartbeat.beat()
        #expect(world.source.pendingReads.isEmpty, "nor on a beat while it is out")

        world.writes.end([id])
        world.heartbeat.beat()
        #expect(world.source.pendingReads.count == 1)
    }

    /// An app force-quit while hung is the commonest way out of one, and it takes its windows at once.
    @Test func anAppThatQuitOwesNoFrames() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.unansweredReads = .max

        world.watcher.handle(.windowMoved(id))
        world.watcher.handle(.appTerminated(100))
        let reads = world.source.frameReads.count
        world.heartbeat.beat()

        #expect(world.source.frameReads.count == reads)
    }

    @Test func aWindowThatGoesIsNoLongerAskedAbout() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.unansweredReads = .max

        world.watcher.handle(.windowMoved(id))
        let reads = world.source.frameReads.count
        world.watcher.handle(.windowVanished(id))
        world.scheduler.fire(after: WorldWatcher.successionGrace)
        world.heartbeat.beat()

        #expect(world.source.frameReads.count == reads)
    }

    @Test func aWindowWithNoFrameIsNotAskedAgain() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()

        world.watcher.handle(.windowMoved(id))
        #expect(world.source.frameReads == [id])
        world.heartbeat.beat()
        #expect(world.source.frameReads == [id])
    }

    @Test func everyFrameOfASelfAnimatedResizePushesTheAnswerBack() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()

        for step in 1...3 {
            world.source.frames[id] = rect(0, 0, w: Double(600 - step * 20), h: 400)
            world.watcher.handle(.windowMoved(id))
        }
        world.scheduler.fire(after: WorldWatcher.stillnessQuiet)

        // Three waits came due; the two the later reports superseded expire silently.
        let announced = world.recorder.events.filter { $0 == .windowSelfPlaced(id) }
        #expect(announced.count == 1)
        #expect(world.recorder.events.last == .windowSelfPlaced(id))
    }

    /// `dragEnded` answers it, and two answers for one movement would re-place a window the user is
    /// still holding.
    @Test func aPressInsideTheWaitTakesTheWindowBack() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.frames[id] = rect(40, 40)

        world.watcher.handle(.windowMoved(id))
        world.watcher.handle(.mouseDown)
        world.scheduler.fire(after: WorldWatcher.stillnessQuiet)

        #expect(!world.recorder.events.contains(.windowSelfPlaced(id)))
    }

    @Test func aWindowMovingUnderAPressOpensNoWait() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.frames[id] = rect(40, 40)

        world.watcher.handle(.mouseDown)
        world.watcher.handle(.windowMoved(id))

        world.scheduler.fire()
        #expect(!world.recorder.events.contains(.windowSelfPlaced(id)))
    }

    @Test func aWindowDrainingIntoASettleOpensNoWait() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.frames[id] = rect(40, 40)

        world.watcher.handle(.mouseDown)
        world.watcher.handle(.mouseUp)
        world.watcher.handle(.windowMoved(id))
        world.scheduler.fire()

        #expect(world.recorder.events.contains(.dragEnded))
        #expect(!world.recorder.events.contains(.windowSelfPlaced(id)))
    }

    @Test func aWindowThatDiedInsideTheWaitSaysNothing() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.frames[id] = rect(40, 40)

        world.watcher.handle(.windowMoved(id))
        world.watcher.handle(.appTerminated(100))
        world.scheduler.fire(after: WorldWatcher.stillnessQuiet)

        #expect(!world.recorder.events.contains(.windowSelfPlaced(id)))
    }

    @Test func aWaitThatExpiresWithAReadOutStandsDown() throws {
        let world = LiveWorld()
        world.watcher.start()
        let id = try #require(world.id(titled: "term"))
        world.scheduler.fire()
        world.source.holdsFrameReads = true

        world.watcher.handle(.windowMoved(id))              // a read goes out
        world.watcher.handle(.windowMoved(id))              // …and a second report sets the dirty bit
        world.source.answerRead(rect(40, 40))               // the first answers, the re-read goes out
        world.scheduler.fire(after: WorldWatcher.stillnessQuiet)
        #expect(!world.recorder.events.contains(.windowSelfPlaced(id)))

        world.source.answerRead(rect(80, 80))
        world.scheduler.fire(after: WorldWatcher.stillnessQuiet)
        #expect(world.recorder.events.last == .windowSelfPlaced(id))
    }
}

@Suite @MainActor struct WorldWatcherTeardownTests {

    @Test func aQuitAppTakesItsWindowsItsObserverAndItsLaneWithIt() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        let term = try! #require(world.id(titled: "term"))

        world.watcher.handle(.appTerminated(200))

        #expect(world.source.unwatchedApps == [200])
        let destroyed = world.recorder.events.compactMap {
            if case .windowDestroyed(let id) = $0 { return id } else { return nil }
        }
        #expect(destroyed.sorted() == [one, two].sorted())
        #expect(world.registry.ids == [term])
        // And it is genuinely gone: a stale notification about it must not reach the core.
        let before = world.recorder.events.count
        world.watcher.handle(.windowMoved(one))
        world.watcher.handle(.windowAppeared(200))
        #expect(world.recorder.events.count == before)
    }

    @Test func aClosedWindowIsForgottenAndUnwatchedBeforeItIsAnnouncedDead() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))

        // The scan `vanish` asks for is what turns a close into the retirement.
        world.windows.windowsByPid[200] = [world.windows.windowsByPid[200]![1]]
        world.windows.entries = world.windows.entries.filter { $0.number != 2 }
        world.watcher.handle(.windowVanished(id))

        #expect(world.source.unwatchedWindows == [id])
        #expect(world.registry.record(id) == nil)
        #expect(world.recorder.events.last == .windowDestroyed(id))
        // Unwatching needs the record's pid, so it has to happen before the registry lets go — a
        // reversed order silently leaks the registrations it was meant to remove.
        #expect(world.registry.count == 2)
        #expect(world.registry.record(two) != nil, "and only the one window left")
    }

    @Test func aClosedWindowsNumberIsDepartedUntilReconciliationSeesItGone() {
        // The window server keeps listing a closed window for the length of its fade.
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "one"))

        world.windows.windowsByPid[200] = [world.windows.windowsByPid[200]![1]]
        world.watcher.handle(.windowVanished(id))
        #expect(world.registry.departedNumbers == [2])

        world.heartbeat.beat()                                       // still listed: still fading
        #expect(world.registry.departedNumbers == [2])

        world.windows.entries = world.windows.entries.filter { $0.number != 2 }
        world.heartbeat.beat()
        #expect(world.registry.departedNumbers.isEmpty)
    }

    // The destroy that waits for one answer

    /// A native tab group's other tab: listed, off screen, on the window's own rectangle.
    private static func backgroundTab(_ world: LiveWorld, of pid: pid_t, on frame: Rect,
                                      number: CGWindowID = 99) {
        world.windows.entries.append(
            WindowListEntry(number: number, pid: pid, frame: frame, isOnScreen: false))
    }

    @Test func aVanishedWindowIsNotAnnouncedDeadUntilAScanHasBeenAsked() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "one"))
        Self.backgroundTab(world, of: 200, on: rect(700))   // something that could stand in
        world.windows.holdsAnswers = true
        let before = world.recorder.events.count

        world.watcher.handle(.windowVanished(id))

        #expect(world.recorder.events.count == before, "nothing said while the question is out")
        #expect(world.registry.record(id) != nil, "the id is still there to be inherited")
        #expect(world.source.unwatchedWindows.isEmpty)
        // Dead for every other purpose, though: the element is gone and nothing may be read off it.
        world.watcher.handle(.windowMoved(id))
        world.watcher.handle(.windowMinimized(id))
        #expect(world.source.frameReads.isEmpty)
        #expect(world.recorder.events.count == before)
    }

    @Test func aScanThatFindsNoSuccessorRetiresTheIdWithoutWaitingForTheDeadline() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "one"))
        world.windows.windowsByPid[200] = [world.windows.windowsByPid[200]![1]]
        world.windows.entries = world.windows.entries.filter { $0.number != 2 }
        Self.backgroundTab(world, of: 200, on: rect(700))   // a candidate, so the wait is entered

        world.watcher.handle(.windowVanished(id))

        #expect(world.recorder.events.last == .windowDestroyed(id))
        #expect(world.scheduler.pending == 1, "the deadline was set, and is now moot")
        world.scheduler.fire()
        let destroyed = world.recorder.events.filter { $0 == .windowDestroyed(id) }
        #expect(destroyed.count == 1, "and firing it does not announce the same death twice")
    }

    @Test func anAppThatAnswersWithNoWindowsAtAllStillRetiresTheIdAtOnce() {
        // Closing an app's *last* window. The enumerator refuses to read absence from that answer, so
        // this is the case the deferral has to settle itself rather than through `report.departed`.
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "term"))
        world.windows.windowsByPid[100] = []
        world.windows.entries = world.windows.entries.filter { $0.number != 1 }

        world.watcher.handle(.windowVanished(id))

        #expect(world.recorder.events.last == .windowDestroyed(id))
        #expect(world.registry.record(id) == nil)
    }

    @Test func aScanThatStillListsTheWindowSettlesNothingAndTheDeadlineRetiresIt() {
        // The scan was taken before the element died, so it still describes the window.
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "one"))
        Self.backgroundTab(world, of: 200, on: rect(700))   // a candidate, so the wait is entered

        world.watcher.handle(.windowVanished(id))       // the stub still describes window "one"

        #expect(world.registry.record(id) != nil, "a stale picture is not an answer")
        #expect(world.scheduler.delays.last == WorldWatcher.successionGrace)

        world.scheduler.fire()

        #expect(world.recorder.events.last == .windowDestroyed(id))
        #expect(world.registry.record(id) == nil)
        #expect(world.source.unwatchedWindows == [id])
    }

    @Test func aSuccessorFoundByTheScanKeepsTheIdAndTheDeadlinePassesHarmlessly() {
        // ⌘W on a tab group's selected tab: the next tab stands on the group's rectangle.
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "term"))
        let before = world.recorder.events.count

        world.windows.windowsByPid[100] = [scanned(pid: 100, seed: 11,
                                                   bundle: "com.mitchellh.ghostty",
                                                   title: "next tab", frame: rect(0))]
        world.windows.entries = [WindowListEntry(number: 11, pid: 100, frame: rect(0)),
                                 WindowListEntry(number: 2, pid: 200, frame: rect(700)),
                                 WindowListEntry(number: 3, pid: 200, frame: rect(1400))]
        world.watcher.handle(.windowVanished(id))

        #expect(world.recorder.events.count == before, "the core hears nothing at all")
        #expect(world.registry.record(id)?.number == 11, "the id moved onto the tab that took over")

        world.scheduler.fire()

        #expect(world.recorder.events.count == before, "and the deadline cannot retire it afterwards")
        #expect(world.registry.record(id) != nil)
    }

    @Test func anIncompleteScanSettlesNothingAndTheRetryIsWhatFindsTheSuccessor() {
        // The successor is described by AX but not yet listed by the window server.
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "term"))

        world.windows.windowsByPid[100] = [scanned(pid: 100, seed: 11,
                                                   bundle: "com.mitchellh.ghostty",
                                                   title: "next tab", frame: rect(0))]
        world.windows.entries = world.windows.entries.filter { $0.pid != 100 }
        // The announcement's scan can't place it, which leaves an arrival outstanding when the destroy
        // lands.
        world.watcher.handle(.windowAppeared(100))
        world.watcher.handle(.windowVanished(id))

        #expect(world.registry.record(id) != nil, "an unbindable arrival is not a ruled-out successor")

        // The window server catches up, and the scan's own retry is what asks again — ahead of the
        // grace deadline, which is why one is longer than the other.
        world.windows.entries.append(WindowListEntry(number: 11, pid: 100, frame: rect(0)))
        world.scheduler.fire()

        #expect(world.registry.record(id)?.number == 11)
        #expect(!world.recorder.events.contains(.windowDestroyed(id)))
    }

    @Test func aQuitAppRetiresItsVanishingWindowsRatherThanLeavingThemPending() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "one"))
        Self.backgroundTab(world, of: 200, on: rect(700))   // a candidate, so the wait is entered
        world.windows.holdsAnswers = true
        world.watcher.handle(.windowVanished(id))       // still waiting on a scan

        world.watcher.handle(.appTerminated(200))

        let destroyed = world.recorder.events.filter { $0 == .windowDestroyed(id) }
        #expect(destroyed.count == 1)
        world.scheduler.fire()
        #expect(world.recorder.events.filter { $0 == .windowDestroyed(id) }.count == 1)
    }

    /// The ordinary close. Waiting would cost a quarter second of empty column, and an app tearing a
    /// window down is the one least able to answer a scan.
    @Test func aWindowNothingCouldSucceedRetiresWithoutAskingAtAll() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "one"))
        let scans = world.windows.scanCounts[200] ?? 0
        world.windows.holdsAnswers = true          // a scan, if one were asked for, would park here

        world.watcher.handle(.windowVanished(id))

        #expect(world.recorder.events.last == .windowDestroyed(id))
        #expect(world.registry.record(id) == nil)
        #expect(world.windows.scanCounts[200] ?? 0 == scans, "no succession scan was asked for")
        #expect(world.scheduler.pending == 0, "and no deadline was set")
        #expect(world.source.unwatchedWindows == [id])
    }

    /// A tab the window server hasn't listed yet stands on no rectangle, so only the arrival the last
    /// scan couldn't place says a successor is coming.
    @Test func anArrivalTheWindowServerHasNotListedStillEarnsTheWait() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "term"))

        world.windows.windowsByPid[100] = [scanned(pid: 100, seed: 11,
                                                   bundle: "com.mitchellh.ghostty",
                                                   title: "next tab", frame: rect(0))]
        world.windows.entries = world.windows.entries.filter { $0.pid != 100 }
        world.watcher.handle(.windowAppeared(100))     // the tab announces itself; the scan cannot place it
        let before = world.recorder.events.count

        world.watcher.handle(.windowVanished(id))

        #expect(!Array(world.recorder.events.dropFirst(before)).contains(.windowDestroyed(id)),
                "an outstanding arrival is a successor that cannot be seen yet")
        #expect(world.registry.record(id) != nil)

        // And once a scan can account for the app again, the latch lifts: the next close is free.
        world.windows.entries.append(WindowListEntry(number: 11, pid: 100, frame: rect(0)))
        world.scheduler.fire()
        #expect(world.registry.record(id)?.number == 11, "the id moved onto the tab that took over")
    }

    /// ⌘W on a group emira has moved since its other tabs were last shown, so none stands on its rectangle.
    /// AppKit makes the next tab main before destroying the closing one, so that arrival is being scanned
    /// when the destroy lands — and the scan already out is what earns the wait.
    @Test func aDestroyLandingWhileTheAppsArrivalIsBeingScannedWaitsForThatScan() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "term"))
        let lastShown = rect(0, 600)

        world.windows.holdsAnswers = true
        world.windows.entries.append(WindowListEntry(number: 11, pid: 100, frame: lastShown,
                                                     isOnScreen: false))
        world.watcher.handle(.windowAppeared(100))     // the next tab becomes main
        world.watcher.handle(.windowVanished(id))      // …and the closing one is destroyed

        #expect(!world.recorder.events.contains(.windowDestroyed(id)), "the scan out may name a successor")
        #expect(world.registry.record(id) != nil)

        world.windows.windowsByPid[100] = [scanned(pid: 100, seed: 11, bundle: "com.mitchellh.ghostty",
                                                   title: "next tab", frame: rect(0))]
        world.windows.entries = world.windows.entries.filter { $0.pid != 100 }
            + [WindowListEntry(number: 11, pid: 100, frame: rect(0))]
        world.windows.answerScan()

        #expect(world.registry.record(id)?.number == 11, "the id moved onto the tab that took over")
        #expect(!world.recorder.events.contains(.windowDestroyed(id)))
        #expect(!world.created.contains { $0.title == "next tab" }, "and nothing new reached the core")
    }

    @Test func aVanishedWindowWeNeverManagedIsSilence() {
        let world = LiveWorld()
        world.watcher.start()
        let before = world.recorder.events.count

        world.watcher.handle(.windowVanished(WindowId(9_999)))

        #expect(world.recorder.events.count == before)
        #expect(world.source.unwatchedWindows.isEmpty)
    }

    @Test func aWindowThatVanishesMidReadDoesNotGetReReadAfterwards() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "term"))
        world.source.holdsFrameReads = true

        world.watcher.handle(.windowMoved(id))
        world.watcher.handle(.windowMoved(id))              // marks it dirty
        world.watcher.handle(.windowVanished(id))
        world.source.answerRead(rect(40, 40))               // the in-flight read finally answers

        #expect(world.source.frameReads.count == 1)         // no catch-up read for a dead window
    }
}

@Suite @MainActor struct WorldWatcherEventTests {

    @Test func minimizeDeminimizeFocusAndTheMouseButtonsBecomeTheirEvents() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "one"))
        let before = world.recorder.events.count

        world.watcher.handle(.windowMinimized(id))
        world.watcher.handle(.windowDeminimized(id))
        world.watcher.handle(.focusMoved(id))
        world.watcher.handle(.mouseDown)
        world.watcher.handle(.mouseUp)
        world.scheduler.fire()                              // the release settles
        world.watcher.handle(.appActivated(100))

        #expect(Array(world.recorder.events.dropFirst(before)) == [
            .windowMinimized(id), .windowDeminimized(id), .focusChanged(id, origin: .system),
            .dragBegan, .dragReleased, .dragEnded, .appActivated,
        ])
    }

    /// The watcher doesn't guess which presses matter: only a window moving can answer that, and the
    /// reducer is what sees it.
    @Test func aPressThatMovesNothingIsStillBothHalvesOfABracket() {
        let world = LiveWorld()
        world.watcher.start()
        let before = world.recorder.events.count

        for _ in 0..<3 {
            world.watcher.handle(.mouseDown)
            world.watcher.handle(.mouseUp)
        }
        world.scheduler.fire()                              // the last release has nobody to close it

        #expect(Array(world.recorder.events.dropFirst(before))
            == [.dragBegan, .dragReleased, .dragEnded,
                .dragBegan, .dragReleased, .dragEnded,
                .dragBegan, .dragReleased, .dragEnded])
    }

    /// Each activation has discarded a hide.
    @Test func everyActivationReachesTheCoreSeparately() {
        let world = LiveWorld()
        world.watcher.start()
        let before = world.recorder.events.count

        for _ in 0..<3 { world.watcher.handle(.appActivated(100)) }

        #expect(Array(world.recorder.events.dropFirst(before)) == [.appActivated, .appActivated,
                                                                   .appActivated])
    }

    @Test func focusLandingOnAnUnmanagedWindowIsPassedThroughRatherThanSwallowed() {
        // `nil` is a real answer: the user clicked into a window emira declined to bind.
        let world = LiveWorld()
        world.watcher.start()
        world.source.focused[200] = .window(nil)
        let before = world.recorder.events.count

        world.watcher.handle(.focusMovedUnmanaged(200))

        #expect(world.source.focusReads == [200])
        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(nil, origin: .system)])
    }

    @Test func focusLandingOnASheetStaysOnTheWindowItIsAttachedTo() {
        // AppKit posts no focus change when a sheet is dismissed, so `nil` here would never be
        // corrected.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        world.watcher.handle(.focusMoved(one))
        world.source.focused[200] = .window(one)       // the read resolves the sheet to its window
        let before = world.recorder.events.count

        world.watcher.handle(.focusMovedUnmanaged(200))

        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(one, origin: .system)])
    }

    @Test func aWindowThatTookFocusAsItOpenedIsAskedAboutOnceItIsBound() throws {
        let world = LiveWorld()
        world.watcher.start()
        world.source.focused[200] = .window(nil)
        world.watcher.handle(.appActivated(200))
        world.watcher.handle(.focusMovedUnmanaged(200))           // the new window, not bound yet
        world.source.holdsFocusReads = true
        let reads = world.source.focusReads.count
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three",
                    frame: rect(2100)))
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))

        world.watcher.handle(.windowAppeared(200))
        let three = try #require(world.id(titled: "three"))
        #expect(world.source.focusReads.count == reads + 1, "asked once the window is bound")
        world.source.answerFocusRead(.window(three))

        #expect(world.recorder.events.last == .focusChanged(three, origin: .system))
    }

    /// The read that asks again can time out against a JVM, and the report named the element.
    @Test func focusOnAnElementNotYetBoundLandsOnTheWindowItBindsTo() throws {
        let world = LiveWorld()
        world.watcher.start()
        world.watcher.handle(.appActivated(200))
        world.source.focused[200] = .unanswered
        let prompt = element(4)
        world.watcher.handle(.focusMovedUnmanaged(200, element: prompt))

        world.windows.windowsByPid[200]?.append(ScannedWindow(
            observed: ObservedWindow(pid: 200, bundleId: "com.apple.TextEdit", title: "prompt",
                                     role: .standard, frame: rect(2100), isMinimized: false),
            element: prompt))
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))
        world.watcher.handle(.windowAppeared(200))

        let id = try #require(world.id(titled: "prompt"))
        #expect(world.recorder.events.last == .focusChanged(id, origin: .system))
    }

    @Test func anArrivalBoundByAScanAlreadyOutIsAskedAboutToo() throws {
        let world = LiveWorld()
        world.watcher.start()
        world.source.focused[200] = .window(nil)
        world.watcher.handle(.appActivated(200))
        world.windows.holdsAnswers = true
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three",
                    frame: rect(2100)))
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))
        world.heartbeat.beat()                                    // reconciliation's scan, parked
        world.watcher.handle(.windowAppeared(200))                // coalesced into it
        world.watcher.handle(.focusMovedUnmanaged(200))           // the new window, not bound yet
        world.source.holdsFocusReads = true
        let reads = world.source.focusReads.count

        world.windows.answerScan()
        let three = try #require(world.id(titled: "three"))
        #expect(world.created.last?.wasAlreadyOpen == false)
        #expect(world.source.focusReads.count == reads + 1, "asked once the window is bound")
        world.source.answerFocusRead(.window(three))

        #expect(world.recorder.events.last == .focusChanged(three, origin: .system))
    }

    @Test func anArrivalWhileFocusIsOnAManagedWindowAsksNothing() throws {
        let world = LiveWorld()
        world.watcher.start()
        world.watcher.handle(.appActivated(200))
        world.watcher.handle(.focusMoved(try #require(world.id(titled: "one"))))
        let reads = world.source.focusReads.count
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three",
                    frame: rect(2100)))
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))

        world.watcher.handle(.windowAppeared(200))

        #expect(world.id(titled: "three") != nil)
        #expect(world.source.focusReads.count == reads)
    }

    @Test func anUnmanagedFocusTheAppCannotAnswerForIsNotAnAnswer() {
        // The element may be a window arriving that nothing has bound yet, so a timeout read as `nil`
        // would put the core on no window at all.
        let world = LiveWorld()
        world.watcher.start()
        world.source.focused[200] = .unanswered
        let before = world.recorder.events.count

        world.watcher.handle(.focusMovedUnmanaged(200))

        #expect(world.source.focusReads == Array(repeating: 200, count: WorldWatcher.maxUnansweredAttempts))
        #expect(world.recorder.events.count == before, "and nothing invented in its place")
    }

    /// Every activation of an app with no windows open answers this way.
    @Test func aFocusReadThatNamesNoWindowIsLeftToStand() {
        let world = LiveWorld()
        world.watcher.start()
        world.source.focused[200] = .unreadable

        world.watcher.handle(.appActivated(200))
        #expect(world.source.focusReads == Array(repeating: 200, count: WorldWatcher.maxFocusReadAttempts))

        world.heartbeat.beat()
        #expect(world.source.focusReads.count == WorldWatcher.maxFocusReadAttempts, "nor asked on a beat")
    }

    @Test func theHeartbeatAsksWhichWindowHasFocusUntilTheAppSays() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        world.source.focused[200] = .unanswered

        world.watcher.handle(.appActivated(200))
        let budget = world.source.focusReads.count
        #expect(budget == WorldWatcher.maxUnansweredAttempts)
        world.heartbeat.beat()
        #expect(world.source.focusReads.count == budget + 1, "one a beat against a hung app, no more")

        world.source.focused[200] = .window(one)
        world.heartbeat.beat()
        #expect(world.recorder.events.contains(.focusChanged(one, origin: .system)))

        let answered = world.source.focusReads.count
        world.heartbeat.beat()
        #expect(world.source.focusReads.count == answered, "and it stops when it is answered")
    }

    @Test func aFocusReadAnsweredAfterItsAppLostTheKeyboardIsDropped() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        world.source.holdsFocusReads = true
        world.watcher.handle(.appActivated(200))
        world.watcher.handle(.appActivated(100))

        world.source.answerFocusRead(.window(one))

        #expect(!world.recorder.events.contains(.focusChanged(one, origin: .system)))
    }

    @Test func aFocusReadOvertakenOnTheHeartbeatIsNotAskedAgain() {
        let world = LiveWorld()
        world.watcher.start()
        world.source.focused[200] = .unanswered
        world.watcher.handle(.appActivated(200))
        world.watcher.handle(.appActivated(100))
        world.heartbeat.beat()
        let reads = world.source.focusReads.filter { $0 == 200 }.count

        world.heartbeat.beat()

        #expect(world.source.focusReads.filter { $0 == 200 }.count == reads)
    }

    /// A process that has gone answers instantly and forever, and asking it would mint it a lane.
    @Test func anAppThatQuitIsNotAskedWhichWindowHasFocus() {
        let world = LiveWorld()
        world.watcher.start()
        world.source.focused[200] = .unanswered
        world.watcher.handle(.appActivated(200))
        world.watcher.handle(.appTerminated(200))
        let reads = world.source.focusReads.count

        world.heartbeat.beat()

        #expect(world.source.focusReads.count == reads)
    }

    @Test func aFocusReadThatTimesOutIsAskedAgainBeforeItIsBelieved() {
        // The app that just put a sheet up is still animating it in, and a single read times out on it
        // every time.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        world.watcher.handle(.focusMoved(one))
        world.source.holdsFocusReads = true
        world.watcher.handle(.focusMovedUnmanaged(200))
        let before = world.recorder.events.count

        world.source.answerFocusRead(.unanswered)
        #expect(world.recorder.events.count == before, "a timeout alone reports nothing")
        world.source.answerFocusRead(.window(one))

        #expect(world.source.focusReads == [200, 200])
        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(one, origin: .system)])
    }

    @Test func anUnmanagedFocusReadOvertakenByAFocusRequestNeverReachesTheCore() {
        let world = LiveWorld()
        world.watcher.start()
        let term = try! #require(world.id(titled: "term"))
        world.source.holdsFocusReads = true
        world.watcher.handle(.focusMovedUnmanaged(200))
        _ = world.intent.request(term)
        let before = world.recorder.events.count

        world.source.answerFocusRead(.unanswered)

        #expect(world.source.focusReads == [200], "not asked again")
        #expect(world.recorder.events.count == before, "and not even the unanswered `nil`")
    }

    // Focus reports that are our own, arriving late

    @Test func aStaleEchoOfOurOwnFocusNeverReachesTheCore() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        _ = world.intent.request(one)                 // press 1: the slow app
        _ = world.intent.request(two)                 // press 2, before press 1 has been heard from
        let before = world.recorder.events.count

        world.watcher.handle(.focusMoved(one))        // press 1's echo, arriving second

        #expect(world.recorder.events.count == before, "no focusChanged reached the core")
        #expect(world.source.aliveProbes.isEmpty, "and no round trip was spent deciding")
    }

    @Test func theEchoOfTheLatestFocusIsPassedThroughWithoutAProbe() {
        // No probe: emira named the replacement itself, which is the question the probe exists to ask.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.watcher.handle(.focusMoved(one))        // something to be displaced
        _ = world.intent.request(two)
        let before = world.recorder.events.count

        world.watcher.handle(.focusMoved(two))

        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(two, origin: .ours)])
        #expect(world.source.aliveProbes.isEmpty)
    }

    @Test func aCmdTabLandingBetweenTwoFocusPressesStillReaches() {
        // The suppression is per window, never a blanket deafness for the length of a burst.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        let term = try! #require(world.id(titled: "term"))
        _ = world.intent.request(one)
        _ = world.intent.request(two)
        let before = world.recorder.events.count

        world.watcher.handle(.focusMoved(term))

        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(term, origin: .system)])
    }

    /// The sheet that silenced the app is usually over by the next attempt.
    @Test func aLivenessQuestionTheAppDidNotAnswerIsAskedAgain() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.watcher.handle(.focusMoved(two))
        world.source.unansweredProbes = 1
        let before = world.recorder.events.count

        world.watcher.handle(.focusMoved(one))

        #expect(world.source.aliveProbes == [two, two])
        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(one, origin: .system)])
    }

    @Test func theHeartbeatAsksALivenessQuestionUntilTheAppSays() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.watcher.handle(.focusMoved(two))
        world.source.unansweredProbes = WorldWatcher.maxUnansweredAttempts + 1
        let reported = Event.focusChanged(one, origin: .system)

        world.watcher.handle(.focusMoved(one))
        let budget = world.source.aliveProbes.count
        #expect(budget == WorldWatcher.maxUnansweredAttempts)
        #expect(!world.recorder.events.contains(reported))

        world.heartbeat.beat()
        #expect(world.source.aliveProbes.count == budget + 1, "one a beat against a hung app, no more")
        #expect(!world.recorder.events.contains(reported))

        world.heartbeat.beat()
        #expect(world.recorder.events.contains(reported))

        let answered = world.source.aliveProbes.count
        world.heartbeat.beat()
        #expect(world.source.aliveProbes.count == answered, "and it stops when it is answered")
    }

    @Test func aLivenessAnswerOvertakenByANewerReportReportsNothing() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        let term = try! #require(world.id(titled: "term"))
        world.watcher.handle(.focusMoved(two))
        world.source.holdsProbes = true
        world.watcher.handle(.focusMoved(one))
        world.watcher.handle(.focusMoved(term))     // another app, so reported without asking
        let before = world.recorder.events.count

        world.source.answerProbe(true)

        #expect(world.recorder.events.count == before)
    }

    @Test func aLivenessQuestionAnsweredDeadOnTheHeartbeatReportsNothing() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.watcher.handle(.focusMoved(two))
        world.source.unansweredProbes = WorldWatcher.maxUnansweredAttempts
        world.source.dead = [two]

        world.watcher.handle(.focusMoved(one))
        world.heartbeat.beat()

        #expect(!world.recorder.events.contains(.focusChanged(one, origin: .system)))
    }

    @Test func aSwallowedEchoIsNotWhatTheNextReportIsReadAgainst() {
        // A swallowed echo must not advance the window a new report displaces, or the next real report
        // asks its liveness question about the wrong window.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.watcher.handle(.focusMoved(two))        // the present: focus is on `two`
        _ = world.intent.request(one)
        _ = world.intent.request(two)
        world.watcher.handle(.focusMoved(one))        // swallowed

        world.intentClock.fire()                      // the record runs out
        world.watcher.handle(.focusMoved(one))        // a real click back to `one` after it

        #expect(world.source.aliveProbes == [two], "read against `two`, not the stale `one`")
    }

    @Test func focusIsNeverSuppressedForGood() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        _ = world.intent.request(one)
        _ = world.intent.request(two)
        world.watcher.handle(.focusMoved(one))        // swallowed while the record stands

        world.intentClock.fire()                      // the grace runs out
        let before = world.recorder.events.count
        world.watcher.handle(.focusMoved(one))        // now a genuine Cmd-Tab back to it

        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(one, origin: .system)])
    }

    // Focus reports that are reads, answering late

    @Test func anActivationAsksWhichWindowHasFocusAndReportsIt() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        world.source.focused[200] = .window(one)
        let before = world.recorder.events.count

        world.watcher.handle(.appActivated(200))

        #expect(world.source.focusReads == [200])
        #expect(Array(world.recorder.events.dropFirst(before))
            == [.appActivated, .focusChanged(one, origin: .system)])
    }

    @Test func anActivationReadOvertakenByAFocusRequestNeverReachesTheCore() {
        // Click into TextEdit, then press `focus left` before its lane has answered: the answer names
        // the window the click landed on, which the command has since left.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let term = try! #require(world.id(titled: "term"))
        world.source.holdsFocusReads = true
        world.watcher.handle(.appActivated(200))      // the read goes out on TextEdit's lane
        _ = world.intent.request(term)                // the keypress, while it is out
        let before = world.recorder.events.count

        world.source.answerFocusRead(.window(one))    // the lane answers about the past

        #expect(world.recorder.events.count == before, "no focusChanged reached the core")
    }

    @Test func anActivationReadNothingOvertookStillReachesHoweverLateItAnswers() {
        // The marker is request order, not the clock, and the grace expiring doesn't move it.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        world.source.holdsFocusReads = true
        world.watcher.handle(.appActivated(200))
        world.intentClock.fire()
        let before = world.recorder.events.count

        world.source.answerFocusRead(.window(one))

        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(one, origin: .system)])
    }

    @Test func anUnreadableActivationSaysNothing() {
        // No answer is not `nil`: a busy app would otherwise clear the core's focus every time it
        // came forward.
        let world = LiveWorld()
        world.watcher.start()
        world.source.focused[200] = .unanswered
        let before = world.recorder.events.count

        world.watcher.handle(.appActivated(200))

        #expect(Array(world.recorder.events.dropFirst(before)) == [.appActivated])
    }

    @Test func anActivationOfAnAppWithNothingManagedIsNotAskedAboutItsWindows() {
        // `.appActivated` still reaches: an accessory app coming forward discards a hide too.
        let world = LiveWorld()
        world.watcher.start()
        let before = world.recorder.events.count

        world.watcher.handle(.appActivated(999))

        #expect(world.source.focusReads.isEmpty)
        #expect(Array(world.recorder.events.dropFirst(before)) == [.appActivated])
    }

    @Test func aLivenessProbeOvertakenByAFocusRequestDropsTheReportItWasFor() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        let term = try! #require(world.id(titled: "term"))
        world.watcher.handle(.focusMoved(one))        // the present: focus is on `one`
        world.source.holdsProbes = true
        world.watcher.handle(.focusMoved(two))        // a click on `two`; asks whether `one` lives
        _ = world.intent.request(term)                // the keypress, while the probe is out
        let before = world.recorder.events.count

        world.source.answerProbe(true)

        #expect(world.recorder.events.count == before, "the report about `two` is news about the past")
    }

    // Focus reports macOS made up
    //
    // An app that loses its key window announces a replacement exactly as a Cmd-Tab would. Only whether
    // the displaced window still exists tells them apart.

    @Test func theFirstFocusReportIsPassedStraightThroughWithNothingToAsk() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "one"))
        let before = world.recorder.events.count

        world.watcher.handle(.focusMoved(id))

        #expect(world.source.aliveProbes.isEmpty, "nothing was displaced, so there is no question")
        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(id, origin: .system)])
    }

    @Test func aFocusReportDisplacingALiveWindowIsTheUserAndReaches() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.watcher.handle(.focusMoved(one))
        let before = world.recorder.events.count

        world.watcher.handle(.focusMoved(two))       // a Cmd-Tab: window `one` is still there

        #expect(world.source.aliveProbes == [one])
        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(two, origin: .system)])
    }

    @Test func aFocusReportBackfillingADeadWindowIsDropped() {
        // ⌘W on the focused window: the app hands focus on before the destroy notification arrives.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.watcher.handle(.focusMoved(one))
        world.source.dead = [one]                    // closed, but `windowVanished` hasn't landed yet
        let before = world.recorder.events.count

        world.watcher.handle(.focusMoved(two))

        #expect(world.source.aliveProbes == [one])
        #expect(world.recorder.events.count == before, "no focusChanged reached the core")
    }

    @Test func aReportArrivingAfterTheDestroyIsDroppedWithoutAskingAnyone() {
        // The other notification order: `windowVanished` first, so the registry has already forgotten
        // the window and answers the question for free.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.watcher.handle(.focusMoved(one))
        world.watcher.handle(.windowVanished(one))
        let before = world.recorder.events.count

        world.watcher.handle(.focusMoved(two))

        #expect(world.source.aliveProbes.isEmpty, "the registry knew; no round trip was spent")
        #expect(world.recorder.events.count == before)
    }

    @Test func aDestroyLandingWhileTheProbeIsOutRetiresTheReport() {
        // The probe was asked before the element died; the re-check on the way back catches it.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.watcher.handle(.focusMoved(one))
        world.source.holdsProbes = true

        world.watcher.handle(.focusMoved(two))
        world.watcher.handle(.windowVanished(one))
        let before = world.recorder.events.count
        world.source.answerProbe(true)               // stale: taken before the element was invalidated

        #expect(world.recorder.events.count == before)
    }

    @Test func onlyTheOneBackfilledReportIsLostAndFocusTracksNormallyAfterIt() {
        // The dropped report still updates what the next one is read against.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        let term = try! #require(world.id(titled: "term"))
        world.watcher.handle(.focusMoved(one))
        world.source.dead = [one]

        world.watcher.handle(.focusMoved(two))        // dropped: `one` is gone
        let before = world.recorder.events.count
        world.watcher.handle(.focusMoved(term))       // a real Cmd-Tab a moment later

        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(term, origin: .system)],
                "read against `two`, which is alive")
    }

    // The two edges of that question: the app that lost the window, while it is the active one
    //
    // A close lands when its app gets to it, so it can land either side of a click on another app.

    @Test func aBackgroundAppPickingItsNextKeyWindowIsNotFocus() {
        // The click reached TextEdit first; Ghostty then closes the window and announces the replacement
        // it will show when it next comes forward.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let term = try! #require(world.id(titled: "term"))
        world.source.focused[200] = .window(one)
        world.watcher.handle(.appActivated(200))      // the click
        let before = world.recorder.events.count

        world.watcher.handle(.focusMoved(term))
        world.watcher.handle(.focusMovedUnmanaged(100))

        #expect(world.recorder.events.count == before, "no focusChanged reached the core")
        #expect(world.source.aliveProbes.isEmpty)
        #expect(world.source.focusReads == [200], "and the background app was not asked")
    }

    @Test func theActiveAppsOwnReportIsStillFocus() {
        // ⌘` between an app's own windows posts nothing but this notification.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.source.focused[200] = .window(one)
        world.watcher.handle(.appActivated(200))
        let before = world.recorder.events.count

        world.watcher.handle(.focusMoved(two))

        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(two, origin: .system)])
    }

    @Test func aClickAwayFromAClosingWindowIsNotABackfill() {
        // The other order: the click displaces the window on its way out. Only Ghostty can fill a hole
        // Ghostty left.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let term = try! #require(world.id(titled: "term"))
        world.watcher.handle(.focusMoved(term))
        world.source.dead = [term]                    // closed, its destroy not yet here
        world.source.focused[200] = .window(one)
        let before = world.recorder.events.count

        world.watcher.handle(.appActivated(200))

        #expect(world.source.aliveProbes.isEmpty, "nothing to ask of a window another app left")
        #expect(Array(world.recorder.events.dropFirst(before))
            == [.appActivated, .focusChanged(one, origin: .system)])
    }

    @Test func aClickAwayAfterTheDestroyLandedStillReaches() {
        // The same click with the destroy already in: the registry holds the id for its succession wait,
        // which is what still names the app it belonged to.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let term = try! #require(world.id(titled: "term"))
        world.watcher.handle(.focusMoved(term))
        world.watcher.handle(.windowVanished(term))
        world.source.focused[200] = .window(one)
        let before = world.recorder.events.count

        world.watcher.handle(.appActivated(200))

        #expect(Array(world.recorder.events.dropFirst(before))
            == [.appActivated, .focusChanged(one, origin: .system)])
    }

    @Test func theAppMacOSBringsForwardAfterAQuitIsStillABackfill() {
        // A quit is the one close where macOS does choose another app, and the core has already chosen
        // its own successor for the windows the quit took.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let term = try! #require(world.id(titled: "term"))
        world.watcher.handle(.focusMoved(term))
        world.watcher.handle(.appDeparting(100))
        world.source.focused[200] = .window(one)
        let before = world.recorder.events.count

        world.watcher.handle(.appActivated(200))

        #expect(Array(world.recorder.events.dropFirst(before)) == [.appActivated])
    }

    // Focus reported only as a main window
    //
    // A question for the app, since a panel can hold the keyboard while main stays put.

    @Test func aMainWindowMovingWithNoFocusReportIsAskedAbout() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.source.focused[200] = .window(one)
        world.watcher.handle(.appActivated(200))
        world.source.focused[200] = .window(two)      // the click
        let reads = world.source.focusReads.count
        let before = world.recorder.events.count

        world.watcher.handle(.windowBecameMain(two))

        #expect(world.source.focusReads.count == reads + 1)
        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(two, origin: .system)])
    }

    @Test func aMainWindowMovingAfterItsFocusReportAsksNothing() {
        // AppKit's own order: the focus report first, then the main window, naming the same window.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.source.focused[200] = .window(one)
        world.watcher.handle(.appActivated(200))
        world.watcher.handle(.focusMoved(two))
        let reads = world.source.focusReads.count
        let before = world.recorder.events.count

        world.watcher.handle(.windowBecameMain(two))

        #expect(world.source.focusReads.count == reads, "the report already said so")
        #expect(world.recorder.events.count == before)
    }

    @Test func aBackgroundAppsMainWindowMovingIsNotFocus() {
        let world = LiveWorld()
        world.watcher.start()
        let two = try! #require(world.id(titled: "two"))
        let term = try! #require(world.id(titled: "term"))
        world.source.focused[100] = .window(term)
        world.watcher.handle(.appActivated(100))
        let reads = world.source.focusReads.count
        let before = world.recorder.events.count

        world.watcher.handle(.windowBecameMain(two))

        #expect(world.source.focusReads.count == reads, "the background app was not asked")
        #expect(world.recorder.events.count == before)
    }

    @Test func ourOwnFocusEchoedOnlyAsAMainWindowIsOurs() {
        // `focus right` between two windows of such an app: the read is the echo.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.source.focused[200] = .window(one)
        world.watcher.handle(.appActivated(200))
        _ = world.intent.request(two)
        world.source.focused[200] = .window(two)
        let before = world.recorder.events.count

        world.watcher.handle(.windowBecameMain(two))

        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(two, origin: .ours)])
    }

    @Test func aMainWindowBackfillingADeadWindowIsDropped() {
        // ⌘W, and the app makes its next window main before the destroy lands.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        world.source.focused[200] = .window(one)
        world.watcher.handle(.appActivated(200))
        world.source.dead = [one]
        world.source.focused[200] = .window(two)
        let before = world.recorder.events.count

        world.watcher.handle(.windowBecameMain(two))

        #expect(world.source.aliveProbes == [one])
        #expect(world.recorder.events.count == before, "no focusChanged reached the core")
    }

    // What the record swallowed, asked again as it clears

    @Test func aClickTheRecordTookForAnEchoIsReportedWhenItClears() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let term = try! #require(world.id(titled: "term"))
        _ = world.intent.request(one)                 // the fence, raising the pin
        _ = world.intent.request(term)                // a close's successor after it
        world.source.focused[200] = .window(one)
        world.watcher.handle(.appActivated(200))      // the click on the pin: `stale`
        let before = world.recorder.events.count

        world.intentClock.fire()                      // the record clears

        #expect(world.source.focusReads == [200, 200], "the active app is asked once more")
        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(one, origin: .system)])
    }

    @Test func aRequestIssuedWhileTheSettleReadIsOutOvertakesIt() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let term = try! #require(world.id(titled: "term"))
        _ = world.intent.request(one)
        world.source.focused[200] = .window(one)
        world.watcher.handle(.appActivated(200))
        world.source.holdsFocusReads = true
        world.intentClock.fire()                      // the settle read goes out
        _ = world.intent.request(term)                // a keypress before it answers
        let before = world.recorder.events.count

        world.source.answerFocusRead(.window(one))

        #expect(world.recorder.events.count == before, "the next clearing asks again")
    }

    @Test func nothingIsAskedBeforeAnyAppHasComeForward() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        _ = world.intent.request(one)
        let before = world.recorder.events.count

        world.intentClock.fire()

        #expect(world.source.focusReads.isEmpty)
        #expect(world.recorder.events.count == before)
    }

    @Test func theFocusWeLastWroteStillStandingIsNoNews() {
        // Switch to a workspace, then on to an empty one before the record clears: the window the first
        // switch focused is still key when the clearing reads it, and the core has already left it.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        _ = world.intent.request(one)
        world.source.focused[200] = .window(one)
        world.watcher.handle(.appActivated(200))      // the echo: `expected`
        let before = world.recorder.events.count

        world.intentClock.fire()

        #expect(world.source.focusReads == [200, 200], "the active app is still asked")
        #expect(world.recorder.events.count == before)
    }

    @Test func aPinTheFenceBroughtForwardIsNotAFocusWeWrote() {
        // The fence's request is the newest on the record and its owed focus never followed, so the core
        // must hear of the pin from the clearing.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let term = try! #require(world.id(titled: "term"))
        _ = world.intent.request(term)
        _ = world.intent.request(one, for: .stacking)
        world.source.focused[200] = .window(one)
        world.watcher.handle(.appActivated(200))
        let before = world.recorder.events.count

        world.intentClock.fire()

        #expect(Array(world.recorder.events.dropFirst(before)) == [.focusChanged(one, origin: .system)])
    }

    @Test func minimizingAWindowWeDoNotManageIsSilence() {
        let world = LiveWorld()
        world.watcher.start()
        let before = world.recorder.events.count

        world.watcher.handle(.windowMinimized(WindowId(9_999)))

        #expect(world.recorder.events.count == before)
    }
}

@Suite @MainActor struct WorldWatcherReconcileTests {

    @Test func aWindowNoNotificationEverMentionedIsFoundAndAdopted() {
        let world = LiveWorld()
        world.watcher.start()
        #expect(world.created.count == 3)

        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three", frame: rect(2100)))
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))

        world.heartbeat.beat()

        #expect(world.created.map(\.title) == ["two", "one", "term", "three"])
    }

    @Test func aWindowFoundByReconciliationIsOneWeMetAlreadyOpen() {
        // Open before emira but off the glass at boot (another Space), and adopted when it comes back.
        let world = LiveWorld()
        world.windows.entries.append(
            WindowListEntry(number: 4, pid: 200, frame: rect(2100), isOnScreen: false))
        world.watcher.start()
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three", frame: rect(2100)))
        world.windows.entries.removeAll { $0.number == 4 }
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))

        world.heartbeat.beat()

        #expect(world.created.last?.title == "three")
        #expect(world.created.last?.wasAlreadyOpen == true)
    }

    @Test func aWindowOpenedSinceBootIsAnArrivalWhicheverScanFindsItFirst() {
        let world = LiveWorld()
        world.watcher.start()
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three", frame: rect(2100)))
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))

        world.heartbeat.beat()

        #expect(world.created.last?.title == "three")
        #expect(world.created.last?.wasAlreadyOpen == false)
    }

    @Test func aWindowFillingADisplayIsAskedWhetherItIsInFullScreen() throws {
        let world = LiveWorld()
        world.watcher.start()
        let two = try #require(world.id(titled: "two"))
        let display = Rect(x: 0, y: 0, width: 2000, height: 1000)
        world.windows.screens = [display]
        world.source.fullScreen = [two]
        world.source.frames[two] = display
        world.watcher.handle(.windowMoved(two))
        #expect(world.recorder.events.contains(.windowFullScreen(two, true)))

        world.source.fullScreen = []
        world.source.frames[two] = rect(1400)
        world.watcher.handle(.windowMoved(two))
        #expect(world.recorder.events.last == .windowFullScreen(two, false))
    }

    @Test func anAppWithAWindowInFullScreenKeepsTheWindowsItsScanCannotSee() throws {
        let world = LiveWorld()
        world.watcher.start()
        let one = try #require(world.id(titled: "one"))
        let two = try #require(world.id(titled: "two"))
        let display = Rect(x: 0, y: 0, width: 2000, height: 1000)
        world.windows.screens = [display]
        world.source.fullScreen = [two]
        world.source.frames[two] = display
        world.watcher.handle(.windowMoved(two))

        world.windows.windowsByPid[200]?.removeAll { $0.observed.title == "one" }
        world.windows.entries = world.windows.entries.map {
            $0.number == 2 ? WindowListEntry(number: 2, pid: 200, frame: rect(700), isOnScreen: false) : $0
        }
        world.watcher.handle(.windowAppeared(200))
        #expect(!world.recorder.events.contains(.windowDestroyed(one)))
    }

    /// Every move a window reports under our write is that write's echo, so the landing is the frame that
    /// shows full screen.
    @Test func aWriteThatLandsInFullScreenIsAskedWhetherItIs() throws {
        let world = LiveWorld()
        world.watcher.start()
        let two = try #require(world.id(titled: "two"))
        let display = Rect(x: 0, y: 0, width: 2000, height: 1000)
        world.windows.screens = [display]
        world.source.fullScreen = [two]
        world.source.frames[two] = display

        world.writes.begin([two])
        world.watcher.handle(.windowMoved(two))                   // the echo, dropped unread
        #expect(!world.recorder.events.contains(.windowFullScreen(two, true)))
        world.writes.end([two])
        world.watcher.landed(two, at: display)
        #expect(world.recorder.events.contains(.windowFullScreen(two, true)))
    }

    /// WebKit's video player is a window made in full screen at the display's size that never moves, so
    /// its adoption is the one frame that can say so.
    @Test func aWindowAdoptedInFullScreenKeepsItsAppsOtherWindows() throws {
        let world = LiveWorld()
        world.watcher.start()
        let one = try #require(world.id(titled: "one"))
        let display = Rect(x: 0, y: 0, width: 2000, height: 1000)
        world.windows.screens = [display]
        world.source.everythingFullScreen = true
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "player", frame: display))
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: display))
        world.watcher.handle(.windowAppeared(200))
        let player = try #require(world.id(titled: "player"))
        #expect(world.recorder.events.contains(.windowFullScreen(player, true)))

        world.windows.windowsByPid[200]?.removeAll { $0.observed.title == "one" }
        world.windows.entries = world.windows.entries.map {
            $0.number == 2 ? WindowListEntry(number: 2, pid: 200, frame: rect(700), isOnScreen: false) : $0
        }
        world.watcher.handle(.windowAppeared(200))
        #expect(!world.recorder.events.contains(.windowDestroyed(one)))
    }

    @Test func withNothingInFullScreenTheSameAbsenceIsADeparture() throws {
        let world = LiveWorld()
        world.watcher.start()
        let one = try #require(world.id(titled: "one"))
        world.windows.windowsByPid[200]?.removeAll { $0.observed.title == "one" }
        world.windows.entries = world.windows.entries.map {
            $0.number == 2 ? WindowListEntry(number: 2, pid: 200, frame: rect(700), isOnScreen: false) : $0
        }
        world.watcher.handle(.windowAppeared(200))
        #expect(world.recorder.events.contains(.windowDestroyed(one)))
    }

    @Test func aWindowThatStoodUnmanagedForARoundIsMetAlreadyOpen() {
        let world = LiveWorld()
        world.watcher.start()
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))
        world.heartbeat.beat()                                    // a stray AX cannot describe yet
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three", frame: rect(2100)))
        world.heartbeat.beat()

        #expect(world.created.last?.title == "three")
        #expect(world.created.last?.wasAlreadyOpen == true)
    }

    @Test func anAppMissingFromTheBootScanIsStillReachable() {
        // An app running before the daemon sends no `appLaunched`, and `windowAppeared` is gated on
        // already knowing it.
        let world = LiveWorld()
        world.watcher.start()

        let safari = ScanTarget(pid: 300, bundleId: "com.apple.Safari")
        world.windows.targets.append(safari)
        world.windows.windowsByPid[300] = [
            scanned(pid: 300, seed: 5, bundle: "com.apple.Safari", title: "web", frame: rect(2100))]
        world.windows.entries.append(WindowListEntry(number: 5, pid: 300, frame: rect(2100)))

        world.heartbeat.beat()

        #expect(world.created.map(\.title) == ["two", "one", "term", "web"])
        #expect(world.source.watchedApps.contains(300))   // and it is observed from now on
    }

    @Test func anAppTheSweepNeverOffersIsStillAdoptedOnceItsWindowIsSeen() {
        let world = LiveWorld()
        // Open since before emira, so the window is one it meets rather than one it watched open.
        world.windows.unswept.append(ScanTarget(pid: 400, bundleId: "zip.tanner.ping"))
        world.windows.windowsByPid[400] = [
            scanned(pid: 400, seed: 6, bundle: "zip.tanner.ping", title: "General", frame: rect(2100))]
        world.windows.entries.insert(WindowListEntry(number: 6, pid: 400, frame: rect(2100)), at: 0)
        world.watcher.start()
        #expect(world.windows.scanCounts[400] == nil, "the boot sweep did not go near it")

        world.heartbeat.beat()

        #expect(world.created.last?.title == "General")
        #expect(world.created.last?.wasAlreadyOpen == true, "met mid-life, not watched open")
        #expect(world.source.watchedApps.contains(400),
                "and observed from here on, so this route is paid once rather than every interval")
    }

    @Test func anOffScreenStrayNeverReachesTheSweepsExemption() {
        // An off-screen layer-0 entry is no evidence: ordinary apps carry several apiece.
        let world = LiveWorld()
        world.watcher.start()

        world.windows.unswept.append(ScanTarget(pid: 400, bundleId: "zip.tanner.ping"))
        world.windows.windowsByPid[400] = [
            scanned(pid: 400, seed: 6, bundle: "zip.tanner.ping", title: "General", frame: rect(2100))]
        world.windows.entries.append(
            WindowListEntry(number: 6, pid: 400, frame: rect(2100), isOnScreen: false))

        for _ in 0..<5 { world.heartbeat.beat() }

        #expect(world.windows.scanCounts[400] == nil, "never asked, however often the backstop runs")
        #expect(world.created.allSatisfy { $0.title != "General" })
    }

    @Test func anAccountedForDesktopCostsOneWindowListReadAndNoAXAtAll() {
        // `CGWindowListCopyWindowInfo` asks the window server, not any app, so no app can slow it down.
        let world = LiveWorld()
        world.watcher.start()
        let scansAfterBoot = world.windows.scanCounts
        let readsAfterBoot = world.windows.windowListCalls
        let watchesAfterBoot = world.source.watchedApps.count

        world.heartbeat.beat()
        world.heartbeat.beat()

        #expect(world.windows.scanCounts == scansAfterBoot)
        #expect(world.windows.windowListCalls == readsAfterBoot + 2)
        #expect(world.source.watchedApps.count == watchesAfterBoot, "an observed app is not re-asked")
    }

    @Test func reconciliationDoesNotReadTheWindowListWhileAFrameIsBeingPainted() {
        // An app left unobserved, so the notification half, AX work on that app's own lane, has
        // something to do on every round.
        let world = LiveWorld()
        world.source.watchSucceeds = false
        world.watcher.start()
        for _ in 0..<10 { world.scheduler.fire() }          // burn the edge plane's budget
        world.watcher.isPainting = { true }
        let readsSoFar = world.windows.windowListCalls
        let watchesSoFar = world.source.watchedApps.count

        for _ in 0..<3 { world.heartbeat.beat() }

        #expect(world.windows.windowListCalls == readsSoFar, "not one read while a frame is out")
        #expect(world.source.watchedApps.count == watchesSoFar + 6, "the notification half never yielded")

        world.watcher.isPainting = { false }
        world.heartbeat.beat()

        #expect(world.windows.windowListCalls == readsSoFar + 1, "and the next round is an ordinary one")
    }

    // Removal — the half of the standing check the notification stream cannot be trusted for.

    @Test func aWindowThatClosedUnheardIsTakenOffTheStrip() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "two"))

        world.windows.entries.removeAll { $0.number == 3 }
        world.windows.windowsByPid[200]?.removeAll { $0.observed.title == "two" }

        world.heartbeat.beat()

        #expect(world.recorder.events.contains(.windowDestroyed(id)))
        #expect(world.registry.record(id) == nil)
    }

    @Test func aWindowClosedUnheardStillGetsTheSuccessionItsNotificationWouldHaveBought() {
        // Through `vanish`, not straight to `retire`: closing a tab group's selected tab takes its
        // number off the list but must not take the column.
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "term"))
        let before = world.recorder.events.count

        world.windows.windowsByPid[100] = [scanned(pid: 100, seed: 11,
                                                   bundle: "com.mitchellh.ghostty",
                                                   title: "next tab", frame: rect(0))]
        world.windows.entries = [WindowListEntry(number: 11, pid: 100, frame: rect(0)),
                                 WindowListEntry(number: 2, pid: 200, frame: rect(700)),
                                 WindowListEntry(number: 3, pid: 200, frame: rect(1400))]

        world.heartbeat.beat()

        #expect(world.recorder.events.count == before, "the core hears nothing at all")
        #expect(world.registry.record(id)?.number == 11, "the id moved onto the tab that took over")
    }

    @Test func anEmptyWindowListIsAFailedReadRatherThanAnEmptyDesktop() {
        // The grace deadline fires with each beat: a scan that still lists the window settles nothing,
        // so a wait would end on the deadline.
        let world = LiveWorld()
        world.watcher.start()
        world.windows.entries = []

        for _ in 0..<10 { world.heartbeat.beat(); world.scheduler.fire() }

        #expect(world.registry.count == 3, "the whole strip survives an answer we cannot trust")
        #expect(!world.recorder.events.contains { if case .windowDestroyed = $0 { true } else { false } })
    }

    @Test func aWindowThatIsMerelyOffScreenIsStillAWindow() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "two"))
        world.windows.entries = world.windows.entries.map {
            $0.number == 3 ? WindowListEntry(number: 3, pid: 200, frame: rect(1400), isOnScreen: false)
                           : $0
        }

        for _ in 0..<10 { world.heartbeat.beat(); world.scheduler.fire() }

        #expect(world.registry.record(id) != nil)
        #expect(!world.recorder.events.contains(.windowDestroyed(id)))
    }

    // Observer repair — a registration that failed is a state, not a race.

    @Test func anAppThatOutlastedItsWatchBudgetIsAskedAgainForever() {
        let world = LiveWorld()
        world.source.watchSucceeds = false
        world.watcher.start()
        for _ in 0..<10 { world.scheduler.fire() }          // burn the budget
        let exhausted = world.source.watchedApps.count
        #expect(world.scheduler.pending == 0, "the edge plane has given up, as it must")

        world.heartbeat.beat()
        #expect(world.source.watchedApps.count == exhausted + 2, "both apps asked again")

        world.source.watchSucceeds = true
        world.heartbeat.beat()
        let repaired = world.source.watchedApps.count
        world.heartbeat.beat()

        #expect(world.source.watchedApps.count == repaired, "and not once more, now it has taken")
    }

    @Test func aRefusalDuringTheStandingCheckDoesNotSpendAScan() {
        // Through the retry chain, a permanently unobservable app would cost three full scans of it
        // every interval.
        let world = LiveWorld()
        world.source.watchSucceeds = false
        world.watcher.start()
        for _ in 0..<10 { world.scheduler.fire() }
        let scans = world.windows.scanCounts

        for _ in 0..<10 { world.heartbeat.beat() }

        #expect(world.windows.scanCounts == scans)
        #expect(world.scheduler.pending == 0, "and schedules nothing that would")
    }

    // `alreadyOpen`, which a scan reconciliation provoked carries and one a notification provoked does not

    @Test func aWindowFoundBesideAnUnheardCloseIsAskedTheSameQuestionByBothHalves() {
        // Which half adopts the newcomer depends on whether the removal's scan has answered, so both
        // must ask the same question.
        let world = LiveWorld()
        world.watcher.start()

        // Both halves of what the app went deaf through: "two" closed, "three" opened, no notifications.
        world.windows.entries.removeAll { $0.number == 3 }
        world.windows.windowsByPid[200]?.removeAll { $0.observed.title == "two" }
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three", frame: rect(2100)))
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))

        world.heartbeat.beat()

        #expect(world.created.last?.title == "three")
        #expect(world.created.last?.wasAlreadyOpen == false, "opened since boot")
    }

    @Test func aCoalescedStandingCheckIsReplayedAsTheRequestItWas() {
        // Reconciliation's request is coalesced into a scan already out, and the replay must ask
        // reconciliation's question, not the one the scan in flight was answering.
        let world = LiveWorld()
        world.windows.entries.append(
            WindowListEntry(number: 4, pid: 200, frame: rect(2100), isOnScreen: false))
        world.watcher.start()
        world.windows.holdsAnswers = true

        world.watcher.handle(.windowAppeared(200))                  // scan #1, parked on the lane
        // A window open since before boot comes on screen; AX does not describe it yet, so scan #1
        // cannot bind it.
        world.windows.entries.removeAll { $0.number == 4 }
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))
        world.heartbeat.beat()                                      // coalesced into scan #1
        #expect(world.windows.pending.count == 1, "no second scan went onto the lane")

        world.windows.answerScan()                                  // scan #1 answers; the replay parks
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "three", frame: rect(2100)))
        world.windows.answerScan()                                  // the replay answers

        #expect(world.created.last?.title == "three")
        #expect(world.created.last?.wasAlreadyOpen == true, "the replay kept reconciliation's question")
    }

    @Test func aReplayInheritsTheQuestionTheScanItCoalescedIntoWasAsking() {
        // The other way round: what the notification's replay is left to announce is whatever
        // reconciliation's scan missed, which is the stray it went looking for.
        let world = LiveWorld()
        world.windows.entries.append(
            WindowListEntry(number: 4, pid: 200, frame: rect(2100), isOnScreen: false))
        world.watcher.start()
        world.windows.holdsAnswers = true

        // A window emira never heard open, open since before boot: the window server lists it on the
        // glass now, AX cannot describe it yet.
        world.windows.entries.removeAll { $0.number == 4 }
        world.windows.entries.append(WindowListEntry(number: 4, pid: 200, frame: rect(2100)))
        world.heartbeat.beat()                                      // scan #1, parked on the lane
        #expect(world.windows.pending.count == 1)

        world.watcher.handle(.windowAppeared(200))                  // coalesced into scan #1, as a birth
        world.windows.answerScan()                                  // scan #1 binds nothing; replay parks
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 4, bundle: "com.apple.TextEdit", title: "stray", frame: rect(2100)))
        world.windows.answerScan()                                  // the replay answers

        #expect(world.created.last?.title == "stray")
        #expect(world.created.last?.wasAlreadyOpen == true, "the scan in flight was asking about a stray")
    }

    @Test func aWindowThatWillNeverBindIsAskedAboutABoundedNumberOfTimes() {
        // An on-screen layer-0 entry AX will never describe is a real thing.
        let world = LiveWorld()
        world.watcher.start()
        world.windows.entries.append(WindowListEntry(number: 9, pid: 200, frame: rect(2100)))
        let before = world.windows.scanCounts[200] ?? 0

        for _ in 0..<10 { world.heartbeat.beat() }

        #expect((world.windows.scanCounts[200] ?? 0) - before == WorldWatcher.maxReconcileRounds)
    }

    @Test func aWindowThatGoesAwayForfeitsItsHistory() {
        // The window server does reuse numbers.
        let world = LiveWorld()
        world.watcher.start()
        world.windows.entries.append(WindowListEntry(number: 9, pid: 200, frame: rect(2100)))
        for _ in 0..<WorldWatcher.maxReconcileRounds { world.heartbeat.beat() }
        let exhausted = world.windows.scanCounts[200] ?? 0

        world.windows.entries.removeAll { $0.number == 9 }
        world.heartbeat.beat()                                    // forgotten here
        world.windows.entries.append(WindowListEntry(number: 9, pid: 200, frame: rect(2100)))
        world.heartbeat.beat()

        #expect((world.windows.scanCounts[200] ?? 0) == exhausted + 1)
    }

    // A window ordered out posts nothing, and keeps its window-list entry for as long as its process
    // lives.

    @Test func aManagedWindowTheServerHasStoppedShowingIsAskedAbout() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "two"))

        // Ordered out: still listed, no longer on the glass, and AX has stopped describing it.
        world.windows.entries = world.windows.entries.map {
            $0.number == 3
                ? WindowListEntry(number: 3, pid: 200, frame: rect(1400), isOnScreen: false) : $0
        }
        world.windows.windowsByPid[200]?.removeAll { $0.observed.title == "two" }

        world.heartbeat.beat()

        #expect(world.recorder.events.contains(.windowDestroyed(id)))
        #expect(world.registry.record(id) == nil)
    }

    @Test func aWindowOffTheGlassThatAXStillListsIsKeptAndStopsBeingAskedAbout() {
        // AX arbitrates, since a window in the Dock, on another Space or in a background tab is off
        // screen and alive.
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "two"))
        world.windows.entries = world.windows.entries.map {
            $0.number == 3
                ? WindowListEntry(number: 3, pid: 200, frame: rect(1400), isOnScreen: false) : $0
        }
        let before = world.windows.scanCounts[200] ?? 0

        for _ in 0..<10 { world.heartbeat.beat() }

        #expect((world.windows.scanCounts[200] ?? 0) - before == WorldWatcher.maxReconcileRounds)
        #expect(world.registry.record(id) != nil, "and it keeps its place on the strip")
    }

    @Test func aWindowBackOnTheGlassForfeitsItsHistory() {
        let world = LiveWorld()
        world.watcher.start()
        let listed = world.windows.entries
        world.windows.entries = listed.map {
            $0.number == 3
                ? WindowListEntry(number: 3, pid: 200, frame: rect(1400), isOnScreen: false) : $0
        }
        for _ in 0..<WorldWatcher.maxReconcileRounds { world.heartbeat.beat() }
        let exhausted = world.windows.scanCounts[200] ?? 0

        world.windows.entries = listed                            // shown again
        world.heartbeat.beat()                                    // budget returned here
        world.windows.entries = world.windows.entries.map {
            $0.number == 3
                ? WindowListEntry(number: 3, pid: 200, frame: rect(1400), isOnScreen: false) : $0
        }
        world.heartbeat.beat()

        #expect((world.windows.scanCounts[200] ?? 0) == exhausted + 1)
    }

    // A window an app keeps that emira will never manage is written off on reconciliation's budget, or
    // it would hold every departure of that app.

    @Test func aWindowThatClosedUnheardLeavesBesideAWindowItsAppNeverDescribes() {
        let world = LiveWorld()
        // TextEdit keeps an on-screen window AX never describes.
        world.windows.entries.append(WindowListEntry(number: 9, pid: 200, frame: rect(2100)))
        world.watcher.start()
        let id = try! #require(world.id(titled: "two"))

        world.windows.entries = world.windows.entries.map {
            $0.number == 3
                ? WindowListEntry(number: 3, pid: 200, frame: rect(1400), isOnScreen: false) : $0
        }
        world.windows.windowsByPid[200]?.removeAll { $0.observed.title == "two" }

        for _ in 1..<WorldWatcher.maxReconcileRounds { world.heartbeat.beat() }
        #expect(world.registry.record(id) != nil, "young enough to be a successor, so it holds")

        world.heartbeat.beat()
        #expect(world.recorder.events.contains(.windowDestroyed(id)))
        #expect(world.registry.record(id) == nil)
    }

    @Test func aWindowThatClosedUnheardLeavesBesideAWindowItsAppNeverBinds() {
        let world = LiveWorld()
        // TextEdit describes a window no window-list entry stands at, and does every time it is asked.
        world.windows.windowsByPid[200]?.append(
            scanned(pid: 200, seed: 9, bundle: "com.apple.TextEdit", title: "chrome", frame: rect(2100, 500)))
        world.watcher.start()
        let id = try! #require(world.id(titled: "two"))

        world.windows.entries = world.windows.entries.map {
            $0.number == 3
                ? WindowListEntry(number: 3, pid: 200, frame: rect(1400), isOnScreen: false) : $0
        }
        world.windows.windowsByPid[200]?.removeAll { $0.observed.title == "two" }

        world.heartbeat.beat()
        #expect(world.registry.record(id) != nil)

        for _ in 1..<WorldWatcher.maxReconcileRounds { world.heartbeat.beat() }
        #expect(world.recorder.events.contains(.windowDestroyed(id)))
    }

    @Test func aWindowTheServerStopsDrawingIsReportedOnceAndBackAgain() {
        let world = LiveWorld()
        world.watcher.start()
        let id = try! #require(world.id(titled: "two"))
        func drawn(_ alpha: Double) {
            world.windows.entries = world.windows.entries.map {
                $0.number == 3 ? WindowListEntry(number: 3, pid: 200, frame: rect(1400), alpha: alpha) : $0
            }
        }
        func shown() -> [Event] {
            world.recorder.events.filter { if case .windowShown = $0 { true } else { false } }
        }

        drawn(0)                                                  // faded out, still on screen
        world.heartbeat.beat()
        world.heartbeat.beat()
        #expect(shown() == [.windowShown(id, false)], "said once, however many rounds read it")

        drawn(1)
        world.heartbeat.beat()
        #expect(shown() == [.windowShown(id, false), .windowShown(id, true)])
    }

    @Test func aFocusReportAsksAgainOnceAFadeHasHadTimeToFinish() {
        // A reminder snoozed hands focus back as it fades: read at the report, it is still drawn, and
        // read at the next reconciliation, its picture has stood over the desktop for seconds.
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))

        world.watcher.handle(.focusMoved(one))
        world.windows.entries = world.windows.entries.map {
            $0.number == 3 ? WindowListEntry(number: 3, pid: 200, frame: rect(1400), alpha: 0) : $0
        }
        #expect(!world.recorder.events.contains(.windowShown(two, false)), "not before the fade")

        world.scheduler.fire(after: WorldWatcher.fadeAllowance)
        #expect(world.recorder.events.contains(.windowShown(two, false)))
    }

    @Test func theFadeCheckWaitsOutAFrameLoopRatherThanReadingThroughIt() {
        let world = LiveWorld()
        let painting = Shared(true)
        world.watcher.isPainting = { painting.value }
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))

        world.watcher.handle(.focusMoved(one))
        world.windows.entries = world.windows.entries.map {
            $0.number == 3 ? WindowListEntry(number: 3, pid: 200, frame: rect(1400), alpha: 0) : $0
        }
        world.scheduler.fire(after: WorldWatcher.fadeAllowance)
        #expect(!world.recorder.events.contains(.windowShown(two, false)), "not while a frame is in flight")

        painting.value = false
        world.scheduler.fire(after: WorldWatcher.fadeAllowance)
        #expect(world.recorder.events.contains(.windowShown(two, false)))
    }

    @Test func everyManagedWindowsObserverIsOfferedAgainEveryRound() {
        // `AXObserverAddNotification` is a round trip a busy app answers `.cannotComplete`.
        let world = LiveWorld()
        world.watcher.start()
        let term = try! #require(world.id(titled: "term"))
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        let before = world.source.watchedWindows.count

        world.heartbeat.beat()

        let offered = Array(world.source.watchedWindows.dropFirst(before))
        #expect(offered.contains { $0 == (100, [term]) })
        #expect(offered.contains { $0 == (200, [one, two].sorted()) })
    }

    @Test func aForeignWindowLeavingTheGlassIsFannedOutRatherThanLeftToBeNoticed() {
        // Nothing else tells a mask cut against the window server that an unmanaged window closed.
        let world = LiveWorld()
        world.watcher.start()
        let counter = StackCounter()
        world.watcher.onStackChanged = { counter.changes += 1 }
        world.heartbeat.beat()                                    // the first reading to compare against
        let settled = counter.changes

        world.heartbeat.beat()
        #expect(counter.changes == settled, "an unchanged desktop fans nothing out")

        world.windows.entries.removeAll { $0.number == 3 }        // somebody else's window closed
        world.heartbeat.beat()

        #expect(counter.changes == settled + 1)
    }

    @Test func teardownStopsTheTickRatherThanLettingItLandMidCascade() {
        let world = LiveWorld()
        world.watcher.start()
        #expect(world.heartbeat.isRunning)
        #expect(world.heartbeat.interval == WorldWatcher.reconcileInterval)

        world.watcher.stop()

        #expect(world.heartbeat.stopped)
        #expect(!world.heartbeat.isRunning)
    }
}

@Suite @MainActor struct WorldWatcherPointerForwardingTests {

    @Test func everySampleIsForwardedWhetherOrNotAnythingIsHidden() {
        let world = LiveWorld()
        world.watcher.start()
        var seen: [Point] = []
        world.watcher.onPointerMoved = { seen.append($0) }

        for x in stride(from: 0.0, through: 300.0, by: 100) {
            world.watcher.handle(.pointerMoved(Point(x: x, y: 400)))
        }
        #expect(seen.count == 4)
        #expect(seen.first == Point(x: 0, y: 400))
    }

    @Test func aSampleIsNeverAnEventOfItsOwn() {
        let world = LiveWorld()
        world.watcher.start()
        let before = world.recorder.events.count

        for x in stride(from: 0.0, through: 900.0, by: 100) {
            world.watcher.handle(.pointerMoved(Point(x: x, y: 400)))
        }
        #expect(world.recorder.events.count == before)
    }

    @Test func aStoppedWatcherForwardsNothing() {
        let world = LiveWorld()
        world.watcher.start()
        var seen = 0
        world.watcher.onPointerMoved = { _ in seen += 1 }

        world.watcher.stop()
        world.watcher.handle(.pointerMoved(Point(x: 500, y: 400)))
        #expect(seen == 0)
    }
}

@Suite @MainActor struct WorldWatcherDepartureTests {

    @Test func aDepartingAppLosesItsWindowsWithoutLosingItsProcess() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))
        let term = try! #require(world.id(titled: "term"))
        let scans = world.windows.scanCounts[200] ?? 0

        world.watcher.handle(.appDeparting(200))

        let destroyed = world.recorder.events.compactMap {
            if case .windowDestroyed(let id) = $0 { return id } else { return nil }
        }
        #expect(destroyed.sorted() == [one, two].sorted())
        #expect(world.registry.ids == [term])
        #expect(world.source.unwatchedWindows.sorted() == [one, two].sorted())

        // No succession scan: an app on its way out has nothing to take a window's place.
        #expect(world.windows.scanCounts[200] ?? 0 == scans)

        // The app survives it: `.prohibited` is early evidence of a quit, not a death certificate.
        #expect(world.source.unwatchedApps.isEmpty)
        world.watcher.handle(.windowAppeared(200))
        #expect(world.windows.scanCounts[200] ?? 0 == scans + 1)
    }

    @Test func aDepartureIsBoundedByTheWindowsItActuallyHas() {
        let world = LiveWorld()
        world.watcher.start()
        let before = world.recorder.events.count

        world.watcher.handle(.appDeparting(999))            // never seen
        world.watcher.handle(.appDeparting(200))
        world.watcher.handle(.appDeparting(200))            // and again: nothing left to take

        #expect(world.recorder.events.count == before + 2)
    }

    /// ⌘H isn't a close: a destroy would return the windows as fresh columns that had forgotten their
    /// width and place.
    @Test func aHiddenAppBorrowsItsWindowsAndReturnsExactlyWhatItTook() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))

        // `two` is in the Dock, and unhiding an app doesn't bring a minimized window back.
        world.watcher.handle(.windowMinimized(two))
        let before = world.recorder.events.count

        world.watcher.handle(.appHidden(200))
        world.watcher.handle(.appUnhidden(200))

        #expect(Array(world.recorder.events.dropFirst(before)) == [
            .windowHidden(one), .windowUnhidden(one),
        ])
        #expect(world.registry.record(one) != nil)
    }

    @Test func anUnhideReturnsNothingItDidNotTake() {
        let world = LiveWorld()
        world.watcher.start()
        let before = world.recorder.events.count

        world.watcher.handle(.appUnhidden(200))             // never hidden
        world.watcher.handle(.appHidden(999))               // never seen
        world.watcher.handle(.appUnhidden(999))

        #expect(world.recorder.events.count == before)
    }

    @Test func aHiddenAppThatQuitsLeavesNothingBehindToRestore() {
        let world = LiveWorld()
        world.watcher.start()
        let one = try! #require(world.id(titled: "one"))
        let two = try! #require(world.id(titled: "two"))

        world.watcher.handle(.appHidden(200))
        world.watcher.handle(.appDeparting(200))
        let before = world.recorder.events.count
        world.watcher.handle(.appUnhidden(200))

        #expect(world.recorder.events.count == before, "no window came back from the dead")
        #expect(world.registry.ids.allSatisfy { $0 != one && $0 != two })
    }
}
