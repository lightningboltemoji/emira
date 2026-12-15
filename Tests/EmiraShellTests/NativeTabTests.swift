import ApplicationServices
import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

// `kAXWindowsAttribute` lists only a tab group's selected tab, so a tab switch is a window appearing
// while the one emira holds stops being described, with no destroy notification.

/// Every tab in a group reports the group's rectangle.
private let groupFrame = Rect(x: 0, y: 39, width: 600, height: 1100)

private let ghostty = ScanTarget(pid: 100, bundleId: "com.mitchellh.ghostty")

/// A distinct AX element per tab: the registry's reverse map is keyed on element equality.
private func element(_ seed: pid_t) -> AXWindow {
    AXWindow(AXUIElementCreateApplication(seed))
}

private func tab(_ seed: pid_t, title: String, frame: Rect = groupFrame,
                 pid: pid_t = ghostty.pid) -> ScannedWindow {
    ScannedWindow(
        observed: ObservedWindow(pid: pid, bundleId: ghostty.bundleId, title: title,
                                 role: .standard, frame: frame, isMinimized: false),
        element: element(seed))
}

private func entry(_ number: CGWindowID, frame: Rect = groupFrame, onScreen: Bool = true,
                   pid: pid_t = ghostty.pid) -> WindowListEntry {
    WindowListEntry(number: number, pid: pid, frame: frame, isOnScreen: onScreen)
}

@MainActor private final class StubSource: WindowSource {
    var targets: [ScanTarget] = [ghostty]
    var windowsByPid: [pid_t: [ScannedWindow]] = [:]
    var entries: [WindowListEntry] = []
    var screens: [Rect] = []
    var answersInFull = true

    func applications() -> [ScanTarget] { targets }
    func windows(of target: ScanTarget, patient: Bool,
                 then completion: @escaping @MainActor (ScanAnswer) -> Void) {
        completion(ScanAnswer(windows: windowsByPid[target.pid] ?? [], entries: entries,
                              isComplete: answersInFull))
    }
    func windowList() -> [WindowListEntry] { entries }
    func screenAreas() -> [Rect] { screens }
}

@MainActor private struct Group {
    let registry = WindowRegistry()
    let source = StubSource()
    let enumerator: AXEnumerator
    let id: WindowId

    init(at frame: Rect = groupFrame) {
        enumerator = AXEnumerator(source: source, registry: registry)
        source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one", frame: frame)]]
        source.entries = [entry(1, frame: frame)]
        var report: AXEnumerator.Report?
        enumerator.enumerate(apps: [ghostty]) { report = $0 }
        id = report!.snapshots[0].id
    }

    func rescan(ignoring unmanageable: AXEnumerator.Unmanageable = .none) -> AXEnumerator.Report {
        var report: AXEnumerator.Report?
        enumerator.enumerate(apps: [ghostty], ignoring: unmanageable) { report = $0 }
        return report!
    }
}

@Suite @MainActor struct NativeTabSuccessionTests {

    @Test func selectingAnotherTabKeepsTheGroupsIdAndAnnouncesNothing() {
        let group = Group()

        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "tab two")]]
        group.source.entries = [entry(1, onScreen: false), entry(2, onScreen: true)]
        let report = group.rescan()

        #expect(report.succeeded == [group.id])
        #expect(report.snapshots.isEmpty, "a tab switch is not a new window")
        #expect(report.departed.isEmpty, "nor is it a closed one")

        let record = group.registry.record(group.id)
        #expect(record?.number == 2)
        #expect(record?.element == element(2))
        #expect(group.registry.count == 1)
    }

    @Test func rebindingMovesBothDirectionsOfTheLookup() {
        let group = Group()
        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "tab two")]]
        group.source.entries = [entry(1, onScreen: false), entry(2)]
        _ = group.rescan()

        #expect(group.registry.id(for: element(2)) == group.id)
        #expect(group.registry.id(for: element(1)) == nil, "the retired tab speaks for nobody")
        #expect(group.registry.id(forNumber: 2) == group.id)
        #expect(group.registry.id(forNumber: 1) == nil)
    }

    /// The closed tab's number goes with it, so the frame is the only evidence that the newcomer
    /// belongs to the group.
    @Test func closingTheSelectedTabKeepsTheColumnTheGroupWasIn() {
        let group = Group()

        group.source.windowsByPid = [ghostty.pid: [tab(3, title: "tab three")]]
        group.source.entries = [entry(3)]
        let report = group.rescan()

        #expect(report.succeeded == [group.id])
        #expect(report.snapshots.isEmpty)
        #expect(group.registry.record(group.id)?.number == 3)
    }

    /// The newcomer stands exactly where the held window stood, which a frame-matching rule could take
    /// for a succession; but nothing departed.
    @Test func tearingTheSelectedTabOutIsAMoveAndACreation() {
        let group = Group()
        let tornOff = Rect(x: 900, y: 200, width: 600, height: 1100)

        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "still tabbed"),
                                                   tab(1, title: "torn off", frame: tornOff)]]
        group.source.entries = [entry(2), entry(1, frame: tornOff)]
        let report = group.rescan()

        #expect(report.rebound == [group.id], "the torn-off window is the one we already had")
        #expect(report.succeeded.isEmpty)
        #expect(report.departed.isEmpty)
        #expect(report.snapshots.count == 1)
        #expect(report.snapshots.first?.title == "still tabbed")
        #expect(group.registry.record(group.id)?.frame == tornOff)
        #expect(group.registry.count == 2)
    }

    /// "Merge All Windows": one window stops being described with nothing arriving to stand for it.
    @Test func aWindowMergedIntoAnotherGroupDepartsRatherThanSucceeding() {
        let group = Group()
        let elsewhere = Rect(x: 900, y: 39, width: 600, height: 1100)

        group.source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one"),
                                                   tab(2, title: "other", frame: elsewhere)]]
        group.source.entries = [entry(1), entry(2, frame: elsewhere)]
        let other = group.rescan().snapshots[0].id

        group.source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one")]]
        group.source.entries = [entry(1), entry(2, frame: groupFrame, onScreen: false)]
        let report = group.rescan()

        #expect(report.departed == [other])
        #expect(report.succeeded.isEmpty, "nothing arrived — the survivor was already bound")
        #expect(report.snapshots.isEmpty)
        // Reported, not acted on: retiring the id is `WorldWatcher`'s, so that the core hears about it.
        #expect(group.registry.record(group.id) != nil)
    }

    @Test func aWindowAnAppNeverGotToIsNoDeparture() {
        let group = Group()
        let elsewhere = Rect(x: 900, y: 39, width: 600, height: 1100)
        group.source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one"),
                                                   tab(2, title: "other", frame: elsewhere)]]
        group.source.entries = [entry(1), entry(2, frame: elsewhere)]
        _ = group.rescan()

        group.source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one")]]
        group.source.entries = [entry(1), entry(2, frame: elsewhere, onScreen: false)]
        group.source.answersInFull = false
        let report = group.rescan()

        #expect(report.departed.isEmpty)
        #expect(report.isIncomplete, "and it is asked again")
        #expect(report.incompleteApps == [ghostty])
    }
}

// What the succession refuses to guess

@Suite @MainActor struct NativeTabAmbiguityTests {

    /// "One left and one arrived, so they are the same window" would pair these, and a binding is
    /// never revisited.
    @Test func aWindowClosingWhileAnotherOpensElsewhereIsNotASuccession() {
        let group = Group()
        let elsewhere = Rect(x: 900, y: 200, width: 500, height: 700)

        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "unrelated", frame: elsewhere)]]
        group.source.entries = [entry(2, frame: elsewhere)]
        let report = group.rescan()

        #expect(report.succeeded.isEmpty)
        #expect(report.departed == [group.id])
        #expect(report.snapshots.count == 1)
        #expect(report.snapshots[0].id != group.id, "a fresh identity, not an inherited one")
    }

    @Test func twoDeparturesOnOneRectangleBothDepartRatherThanOneWinning() {
        let registry = WindowRegistry()
        let source = StubSource()
        let enumerator = AXEnumerator(source: source, registry: registry)
        let stacked = Rect(x: 400, y: 39, width: 600, height: 1100)

        // Adopted apart: two windows on one rectangle contest their entry and neither binds.
        source.windowsByPid = [ghostty.pid: [tab(1, title: "one"),
                                             tab(2, title: "two", frame: stacked)]]
        source.entries = [entry(1), entry(2, frame: stacked)]
        var first: AXEnumerator.Report?
        enumerator.enumerate(apps: [ghostty]) { first = $0 }
        #expect(first?.snapshots.count == 2)
        let ids = registry.ids

        // Then the user drags one onto the other, so both were last seen on the same rectangle.
        registry.noteFrame(ids[1], groupFrame)

        source.windowsByPid = [ghostty.pid: [tab(3, title: "three")]]
        source.entries = [entry(3)]
        var report: AXEnumerator.Report?
        enumerator.enumerate(apps: [ghostty]) { report = $0 }

        #expect(report?.succeeded.isEmpty == true)
        #expect(report?.departed == ids)
        #expect(report?.snapshots.count == 1, "the newcomer gets an identity of its own")
    }

    @Test func anAppThatDescribesNoWindowsIsNotEvidenceThatItHasNone() {
        let group = Group()

        group.source.windowsByPid = [ghostty.pid: []]
        group.source.entries = [entry(1)]
        let report = group.rescan()

        #expect(report.departed.isEmpty)
        #expect(report.succeeded.isEmpty)
        #expect(group.registry.record(group.id) != nil, "the group is still on the strip")
    }

    @Test func anUnscannedAppsWindowsAreNeverTreatedAsDeparted() {
        let registry = WindowRegistry()
        let source = StubSource()
        let textEdit = ScanTarget(pid: 200, bundleId: "com.apple.TextEdit")
        let enumerator = AXEnumerator(source: source, registry: registry)
        let other = Rect(x: 900, y: 39, width: 600, height: 1100)

        source.targets = [ghostty, textEdit]
        source.windowsByPid = [ghostty.pid: [tab(1, title: "term")],
                               textEdit.pid: [tab(2, title: "doc", frame: other, pid: textEdit.pid)]]
        source.entries = [entry(1), entry(2, frame: other, pid: textEdit.pid)]
        var first: AXEnumerator.Report?
        enumerator.enumerate(apps: [ghostty, textEdit]) { first = $0 }
        #expect(first?.snapshots.count == 2)

        source.windowsByPid[ghostty.pid] = [tab(3, title: "term two")]
        source.entries = [entry(3), entry(2, frame: other, pid: textEdit.pid)]
        var report: AXEnumerator.Report?
        enumerator.enumerate(apps: [ghostty]) { report = $0 }

        #expect(report?.departed.isEmpty == true, "TextEdit was not asked and is not judged")
        #expect(report?.succeeded.count == 1)
        #expect(registry.count == 2)
    }

    /// Off screen like a background tab, but still described by AX.
    @Test func aMinimizedWindowStaysListedAndSoIsNeverADeparture() {
        let group = Group()

        group.source.windowsByPid = [ghostty.pid: [
            ScannedWindow(
                observed: ObservedWindow(pid: ghostty.pid, bundleId: ghostty.bundleId,
                                         title: "tab one", role: .standard, frame: groupFrame,
                                         isMinimized: true),
                element: element(1)),
        ]]
        group.source.entries = [entry(1, onScreen: false)]
        let report = group.rescan()

        #expect(report.departed.isEmpty)
        #expect(report.succeeded.isEmpty)
        #expect(report.rebound == [group.id])
    }
}

// A tab shown for the first time

/// The fixtures are a measured 2560×1440 display with a 30-point menu bar.
@Suite @MainActor struct NativeTabFirstShowTests {

    static let display = Rect(x: 0, y: 0, width: 2560, height: 1440)
    static let visible = Rect(x: 0, y: 30, width: 2560, height: 1410)

    @Test func aNeverShownTabSlidOntoTheScreenStillSucceedsTheGroup() {
        let hanging = Rect(x: 2000, y: 100, width: 900, height: 700)
        let group = Group(at: hanging)
        group.source.screens = [Self.display, Self.visible]

        let landed = Rect(x: 1660, y: 100, width: 900, height: 700)
        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "tab two", frame: landed)]]
        group.source.entries = [entry(1, frame: hanging, onScreen: false), entry(2, frame: landed)]
        let report = group.rescan()

        #expect(report.succeeded == [group.id])
        #expect(report.snapshots.isEmpty, "a tab switch is not a new window")
        #expect(group.registry.record(group.id)?.number == 2)
    }

    @Test func aParkedGroupsTabSlidesOnBothAxes() {
        let parked = Rect(x: 2559, y: 1400, width: 887, height: 1374)
        let group = Group(at: parked)
        group.source.screens = [Self.display, Self.visible]

        let landed = Rect(x: 1673, y: 66, width: 887, height: 1374)
        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "tab two", frame: landed)]]
        group.source.entries = [entry(1, frame: parked, onScreen: false), entry(2, frame: landed)]

        #expect(group.rescan().succeeded == [group.id])
    }

    @Test func theSameSizeAnywhereButTheSlidRectangleIsNotASuccessor() {
        let hanging = Rect(x: 2000, y: 100, width: 900, height: 700)
        let group = Group(at: hanging)
        group.source.screens = [Self.display, Self.visible]

        let elsewhere = Rect(x: 300, y: 100, width: 900, height: 700)
        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "other", frame: elsewhere)]]
        group.source.entries = [entry(1, frame: hanging, onScreen: false), entry(2, frame: elsewhere)]
        let report = group.rescan()

        #expect(report.succeeded.isEmpty)
        #expect(report.departed == [group.id])
        #expect(report.snapshots.count == 1)
    }

    @Test func aGroupOnTheScreenIsSucceededOnlyWhereItStands() {
        let group = Group()
        group.source.screens = [Self.display, Self.visible]

        let nudged = Rect(x: groupFrame.minX + 40, y: groupFrame.minY, width: groupFrame.width,
                          height: groupFrame.height)
        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "other", frame: nudged)]]
        group.source.entries = [entry(1, onScreen: false), entry(2, frame: nudged)]

        #expect(group.rescan().succeeded.isEmpty)
    }

    @Test func aRectangleTooBigForTheScreenHasNoSlidPlace() {
        #expect(WindowIdentity.slid(Rect(x: 0, y: 0, width: 3000, height: 700), into: Self.display) == nil)
        #expect(WindowIdentity.slid(Rect(x: -400, y: 100, width: 900, height: 700), into: Self.display)
                    == Rect(x: 0, y: 100, width: 900, height: 700))
    }
}

// What the rest of the shell is told

@Suite @MainActor struct NativeTabWatcherTests {

    @MainActor private final class StubObservationSource: ObservationSource {
        private(set) var watchedWindows: [(pid_t, [WindowId])] = []
        private(set) var unwatchedWindows: [WindowId] = []
        var frames: [WindowId: Rect] = [:]

        func start(_ deliver: @escaping @MainActor (WorldObservation) -> Void) {}
        func watch(app: ScanTarget, then: @escaping @MainActor (Bool) -> Void) { then(true) }
        func watch(windows: [WindowId], of app: pid_t) {
            watchedWindows.append((app, windows.sorted()))
        }
        func unwatch(window: WindowId, of app: pid_t) { unwatchedWindows.append(window) }
        func unwatch(app: pid_t) {}
        func readFrame(of window: WindowId, then: @escaping @MainActor (FrameRead) -> Void) {
            then(frames[window].map(FrameRead.frame) ?? .gone)
        }
        func isAlive(_ window: WindowId, then: @escaping @MainActor (Bool?) -> Void) { then(true) }
        func focusedWindow(of app: pid_t, then: @escaping @MainActor (FocusedWindowRead) -> Void) {
            then(.unreadable)
        }
    }

    @MainActor private final class ImmediateScheduler: DelayScheduler {
        func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {}
    }

    @MainActor private struct Harness {
        let observation = StubObservationSource()
        let windows = StubSource()
        let registry = WindowRegistry()
        let recorder = Recorder()
        let watcher: WorldWatcher

        @MainActor init() {
            watcher = WorldWatcher(
                source: observation,
                enumerator: AXEnumerator(source: windows, registry: registry),
                registry: registry,
                scheduler: ImmediateScheduler(),
                intent: FocusIntent(scheduler: ImmediateScheduler()),
                sink: recorder.sink)
            windows.windowsByPid = [ghostty.pid: [tab(1, title: "tab one")]]
            windows.entries = [entry(1)]
            watcher.start()
        }
    }

    @Test func aTabSwitchReachesTheCoreAsSilence() {
        let harness = Harness()
        let created = harness.recorder.events.count

        harness.windows.windowsByPid = [ghostty.pid: [tab(2, title: "tab two")]]
        harness.windows.entries = [entry(1, onScreen: false), entry(2)]
        harness.watcher.handle(.windowAppeared(ghostty.pid))

        #expect(harness.recorder.events.count == created, "no event at all")
        #expect(harness.registry.count == 1)
    }

    /// Without the un-watch first, `watch(windows:)` would skip an id it already has, leaving the live
    /// tab unobserved.
    @Test func aSuccessionRewatchesTheIdOnItsNewElement() {
        let harness = Harness()
        let id = harness.registry.ids[0]

        harness.windows.windowsByPid = [ghostty.pid: [tab(2, title: "tab two")]]
        harness.windows.entries = [entry(1, onScreen: false), entry(2)]
        harness.watcher.handle(.windowAppeared(ghostty.pid))

        #expect(harness.observation.unwatchedWindows.contains(id))
        #expect(harness.observation.watchedWindows.last?.1 == [id])
        #expect(harness.registry.record(id)?.element == element(2))
    }

    @Test func aDepartureBecomesAWindowDestroyedAndIsForgotten() {
        let harness = Harness()
        let id = harness.registry.ids[0]
        let elsewhere = Rect(x: 900, y: 200, width: 500, height: 700)

        harness.windows.windowsByPid = [ghostty.pid: [tab(2, title: "unrelated", frame: elsewhere)]]
        harness.windows.entries = [entry(2, frame: elsewhere)]
        harness.watcher.handle(.windowAppeared(ghostty.pid))

        let destroyed = harness.recorder.events.compactMap {
            if case .windowDestroyed(let id) = $0 { return id } else { return nil }
        }
        #expect(destroyed == [id])
        #expect(harness.observation.unwatchedWindows.contains(id))
        #expect(harness.registry.record(id) == nil)
    }

    /// So the reducer never holds both the window leaving the strip and the one taking its place.
    @Test func aDepartureIsAnnouncedBeforeTheCreationThatDisplacedIt() {
        let harness = Harness()
        let elsewhere = Rect(x: 900, y: 200, width: 500, height: 700)
        let baseline = harness.recorder.events.count   // the boot scan's own creation

        harness.windows.windowsByPid = [ghostty.pid: [tab(2, title: "unrelated", frame: elsewhere)]]
        harness.windows.entries = [entry(2, frame: elsewhere)]
        harness.watcher.handle(.windowAppeared(ghostty.pid))

        let kinds: [String] = harness.recorder.events.dropFirst(baseline).compactMap {
            switch $0 {
            case .windowDestroyed: return "destroyed"
            case .windowCreated: return "created"
            default: return nil
            }
        }
        #expect(kinds == ["destroyed", "created"])
    }

    /// A drag moves a window without a scan, so without the read the next tab switch would look for the
    /// group at the rectangle it left.
    @Test func aFrameReadKeepsTheRegistrysRectangleInStep() {
        let harness = Harness()
        let id = harness.registry.ids[0]
        let dragged = Rect(x: 320, y: 500, width: 600, height: 1100)
        harness.observation.frames = [id: dragged]

        harness.watcher.handle(.windowMoved(id))
        #expect(harness.registry.record(id)?.frame == dragged)

        harness.windows.windowsByPid = [ghostty.pid: [tab(2, title: "tab two", frame: dragged)]]
        harness.windows.entries = [entry(1, frame: dragged, onScreen: false),
                                   entry(2, frame: dragged)]
        harness.watcher.handle(.windowAppeared(ghostty.pid))

        #expect(harness.registry.record(id)?.number == 2)
        #expect(harness.registry.count == 1)
    }
}

// Absence is only read from a complete answer

@Suite @MainActor struct NativeTabIncompleteScanTests {

    /// A scan that can't see every arrival can't be trusted about what left either.
    @Test func anUnbindableArrivalSuspendsJudgementAboutTheAppsDepartures() {
        let group = Group()

        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "tab two")]]
        group.source.entries = []
        let report = group.rescan()

        #expect(report.departed.isEmpty, "the group keeps its column until the picture is complete")
        #expect(report.succeeded.isEmpty)
        #expect(report.isIncomplete, "and the scan says it is worth asking again")
        #expect(group.registry.record(group.id) != nil)
    }

    @Test func anOnScreenWindowAXDidNotDescribeSuspendsJudgementToo() {
        let group = Group()
        let elsewhere = Rect(x: 900, y: 39, width: 600, height: 1100)

        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "tab two")]]
        group.source.entries = [entry(2), entry(9, frame: elsewhere)]
        let report = group.rescan()

        #expect(report.departed.isEmpty)
        #expect(report.succeeded.isEmpty)
        #expect(report.unclaimed == 1)
    }

    /// An app can keep an on-screen window emira will never manage. Read as a successor still to be
    /// placed, it would hold every other window of that app on the strip after it closed, and only the
    /// caller knows its history.
    @Test func anEntryTheCallerHasWrittenOffDoesNotSuspendJudgement() {
        let group = Group()
        let elsewhere = Rect(x: 900, y: 39, width: 600, height: 1100)
        let panel = Rect(x: 1500, y: 800, width: 300, height: 200)

        group.source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one"),
                                                   tab(2, title: "other", frame: elsewhere)]]
        group.source.entries = [entry(1), entry(2, frame: elsewhere), entry(9, frame: panel)]
        let other = group.rescan().snapshots[0].id

        group.source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one")]]
        group.source.entries = [entry(1), entry(2, frame: elsewhere, onScreen: false),
                                entry(9, frame: panel)]

        #expect(group.rescan().departed.isEmpty, "not written off, the panel is the race being waited out")
        #expect(group.rescan(ignoring: AXEnumerator.Unmanageable(entries: [9])).departed == [other])
    }

    /// The same from AX's side: a window it describes that never binds.
    @Test func aRejectionTheCallerHasWrittenOffDoesNotSuspendJudgement() {
        let group = Group()
        let elsewhere = Rect(x: 900, y: 39, width: 600, height: 1100)
        let chrome = tab(7, title: "chrome", frame: Rect(x: 1500, y: 800, width: 300, height: 200))

        group.source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one"),
                                                   tab(2, title: "other", frame: elsewhere), chrome]]
        group.source.entries = [entry(1), entry(2, frame: elsewhere)]
        let other = group.rescan().snapshots[0].id

        group.source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one"), chrome]]
        group.source.entries = [entry(1), entry(2, frame: elsewhere, onScreen: false)]

        #expect(group.rescan().departed.isEmpty)
        #expect(group.rescan(ignoring: AXEnumerator.Unmanageable(windows: [element(7)])).departed == [other])
    }

    @Test func aWrittenOffWindowLeavesTheRaceForEveryOther() {
        let panel = Rect(x: 1500, y: 800, width: 300, height: 200)
        let unmanageable = AXEnumerator.Unmanageable(entries: [9])

        let switched = Group()
        switched.source.windowsByPid = [ghostty.pid: [tab(2, title: "tab two")]]
        switched.source.entries = [entry(1, onScreen: false), entry(2), entry(9, frame: panel)]
        #expect(switched.rescan(ignoring: unmanageable).succeeded == [switched.id])

        let made = Group()
        made.source.windowsByPid = [ghostty.pid: [tab(2, title: "tab two")]]
        made.source.entries = [entry(1, onScreen: false), entry(9, frame: panel)]
        let report = made.rescan(ignoring: unmanageable)
        #expect(report.departed.isEmpty, "the new tab is not the panel, and is still the race")
        #expect(made.registry.record(made.id) != nil)
    }

    /// A busy app can fail one window's snapshot while answering for the rest. Retiring it would be for
    /// good, since no second `AXWindowCreated` comes for a window that never closed.
    @Test func aWindowTheWindowServerStillShowsOnScreenIsNotADeparture() {
        let group = Group()
        let elsewhere = Rect(x: 900, y: 39, width: 600, height: 1100)

        group.source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one"),
                                                   tab(2, title: "other", frame: elsewhere)]]
        group.source.entries = [entry(1), entry(2, frame: elsewhere)]
        let other = group.rescan().snapshots[0].id

        // Unlike `aWindowMergedIntoAnotherGroupDepartsRatherThanSucceeding`, the entry stays on screen.
        group.source.windowsByPid = [ghostty.pid: [tab(1, title: "tab one")]]
        group.source.entries = [entry(1), entry(2, frame: elsewhere)]
        let report = group.rescan()

        #expect(report.departed.isEmpty)
        #expect(report.undescribed == [other])
        #expect(report.isIncomplete, "so the scan asks again rather than accepting the silence")
        #expect(group.registry.record(other) != nil, "the column is still on the strip")
    }

    /// A successor on the departed tab's rectangle is stronger evidence than a window list that hasn't
    /// yet taken the retired tab off screen.
    @Test func aSuccessionIsNotSecondGuessedByAWindowServerThatHasNotCaughtUp() {
        let group = Group()

        group.source.windowsByPid = [ghostty.pid: [tab(2, title: "tab two")]]
        group.source.entries = [entry(1, onScreen: true), entry(2, onScreen: true)]
        let report = group.rescan()

        #expect(report.succeeded == [group.id])
        #expect(report.undescribed.isEmpty)
        #expect(group.registry.record(group.id)?.number == 2)
    }

    @Test func oneAppsIncompleteAnswerDoesNotSuspendAnothersSuccession() {
        let registry = WindowRegistry()
        let source = StubSource()
        let textEdit = ScanTarget(pid: 200, bundleId: "com.apple.TextEdit")
        let enumerator = AXEnumerator(source: source, registry: registry)
        let docFrame = Rect(x: 900, y: 39, width: 600, height: 1100)

        source.targets = [ghostty, textEdit]
        source.windowsByPid = [ghostty.pid: [tab(1, title: "term")],
                               textEdit.pid: [tab(2, title: "doc", frame: docFrame,
                                                  pid: textEdit.pid)]]
        source.entries = [entry(1), entry(2, frame: docFrame, pid: textEdit.pid)]
        var first: AXEnumerator.Report?
        enumerator.enumerate(apps: [ghostty, textEdit]) { first = $0 }
        // By title: `tab` stamps Ghostty's bundle id on both apps' windows, and the announcement
        // order is the desktop's rather than the scan's.
        let ghosttyId = first!.snapshots.first { $0.title == "term" }!.id

        // Ghostty switches tab cleanly; TextEdit answers with a window the list cannot place.
        source.windowsByPid = [ghostty.pid: [tab(3, title: "term two")],
                               textEdit.pid: [tab(4, title: "doc two", frame: docFrame,
                                                  pid: textEdit.pid)]]
        source.entries = [entry(3), entry(2, frame: docFrame, pid: textEdit.pid)]
        var report: AXEnumerator.Report?
        enumerator.enumerate(apps: [ghostty, textEdit]) { report = $0 }

        #expect(report?.succeeded == [ghosttyId], "Ghostty's answer stands on its own")
        #expect(report?.departed.isEmpty == true)
        #expect(registry.record(ghosttyId)?.number == 3)
    }
}
