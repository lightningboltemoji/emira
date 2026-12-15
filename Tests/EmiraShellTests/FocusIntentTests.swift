import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

@Suite @MainActor struct FocusIntentTests {

    final class ManualScheduler: DelayScheduler {
        private(set) var delays: [TimeInterval] = []
        private var work: [@MainActor () -> Void] = []

        func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
            delays.append(seconds)
            self.work.append(work)
        }

        func fire() {
            let due = work
            work.removeAll()
            for item in due { item() }
        }

        func fireOldest() {
            guard !work.isEmpty else { return }
            work.removeFirst()()
        }
    }

    static func intent(_ scheduler: ManualScheduler) -> FocusIntent {
        FocusIntent(scheduler: scheduler, grace: 0.5)
    }

    static let w1 = WindowId(1)
    static let w2 = WindowId(2)
    static let w3 = WindowId(3)

    // isCurrent: which activation is still wanted

    @Test func aTicketIsCurrentUntilSomethingNewerIsAskedFor() {
        let intent = Self.intent(ManualScheduler())
        let first = intent.request(Self.w1)
        #expect(intent.isCurrent(first))

        let second = intent.request(Self.w2)
        #expect(!intent.isCurrent(first))
        #expect(intent.isCurrent(second))
    }

    @Test func aTicketStaysCurrentAfterItsOwnReportArrives() {
        // The write's completion and its echo reach the main actor by different hops, either first. If
        // a report retired the ticket, an echo that beat the completion would cancel the activation.
        let intent = Self.intent(ManualScheduler())
        let ticket = intent.request(Self.w1)
        #expect(intent.resolve(Self.w1) == .expected)
        #expect(intent.isCurrent(ticket))
    }

    @Test func aTicketStaysCurrentPastTheGrace() {
        // The grace expires the record, not the ordering.
        let clock = ManualScheduler()
        let intent = Self.intent(clock)
        let ticket = intent.request(Self.w1)
        clock.fire()
        #expect(intent.isCurrent(ticket))
        #expect(intent.resolve(Self.w1) == .external)
    }

    // newest: a marker for now, taken before a read leaves on a lane

    @Test func aMarkerTakenBeforeAnyRequestIsCurrentUntilTheFirst() {
        let intent = Self.intent(ManualScheduler())
        let asked = intent.newest
        #expect(intent.isCurrent(asked))

        _ = intent.request(Self.w1)
        #expect(!intent.isCurrent(asked), "a read queued before the request answers about the past")
    }

    @Test func aMarkerTakenAfterARequestIsThatRequest() {
        let intent = Self.intent(ManualScheduler())
        let ticket = intent.request(Self.w1)
        let asked = intent.newest
        #expect(asked == ticket)
        #expect(intent.isCurrent(asked))

        _ = intent.request(Self.w2)
        #expect(!intent.isCurrent(asked))
    }

    @Test func theGraceDoesNotMoveTheMarker() {
        let clock = ManualScheduler()
        let intent = Self.intent(clock)
        _ = intent.request(Self.w1)
        let asked = intent.newest
        clock.fire()
        #expect(intent.isCurrent(asked))
    }

    // resolve: which report is news

    @Test func aReportWithNothingOutstandingIsExternal() {
        let intent = Self.intent(ManualScheduler())
        #expect(intent.resolve(Self.w1) == .external)
    }

    @Test func theEchoOfTheNewestRequestIsExpected() {
        let intent = Self.intent(ManualScheduler())
        _ = intent.request(Self.w1)
        #expect(intent.resolve(Self.w1) == .expected)
    }

    @Test func theEchoOfASupersededRequestIsStale() {
        let intent = Self.intent(ManualScheduler())
        _ = intent.request(Self.w1)
        _ = intent.request(Self.w2)
        #expect(intent.resolve(Self.w1) == .stale)
    }

    @Test func aWindowNobodyAskedForIsExternalEvenMidBurst() {
        // A Cmd-Tab landing between two focus presses is still the user.
        let intent = Self.intent(ManualScheduler())
        _ = intent.request(Self.w1)
        _ = intent.request(Self.w2)
        #expect(intent.resolve(Self.w3) == .external)
    }

    @Test func nilIsAlwaysExternal() {
        // Swallowing it would leave the core's focus on a window the user has stopped typing into.
        let intent = Self.intent(ManualScheduler())
        _ = intent.request(Self.w1)
        #expect(intent.resolve(nil) == .external)
    }

    @Test func aStaleEchoStaysStaleForARepeatReport() {
        // One request can produce two reports: the app's own notification and the read an
        // `NSWorkspace` activation costs.
        let intent = Self.intent(ManualScheduler())
        _ = intent.request(Self.w1)
        _ = intent.request(Self.w2)
        #expect(intent.resolve(Self.w1) == .stale)
        #expect(intent.resolve(Self.w1) == .stale)
    }

    @Test func theRecordClearsAfterTheGraceSoRealFocusIsNeverLostForGood() {
        let clock = ManualScheduler()
        let intent = Self.intent(clock)
        _ = intent.request(Self.w1)
        _ = intent.request(Self.w2)
        #expect(intent.resolve(Self.w1) == .stale)

        clock.fire()

        #expect(intent.resolve(Self.w1) == .external)
        #expect(intent.resolve(Self.w2) == .external)
    }

    @Test func aSupersededDeadlineDoesNotClearALiveRecord() {
        // `DelayScheduler` has no cancellation, so the first press's deadline fires while the second
        // press is still the one being waited on.
        let clock = ManualScheduler()
        let intent = Self.intent(clock)
        _ = intent.request(Self.w1)
        _ = intent.request(Self.w2)

        clock.fireOldest()

        #expect(intent.resolve(Self.w1) == .stale, "the record outlived a deadline it had superseded")
        #expect(intent.resolve(Self.w2) == .expected)

        clock.fireOldest()
        #expect(intent.resolve(Self.w2) == .external)
    }

    // A request for nothing: the focus sink taking the keyboard off every window

    final class Settlements {
        var calls: [WindowId?] = []
    }

    @Test func aRequestForNothingMakesTheFocusAskedForBeforeItStale() {
        // Read as ours, the earlier window's echo would reveal the window the verb has just left.
        let intent = Self.intent(ManualScheduler())
        let first = intent.request(Self.w1)
        let nothing = intent.request(nil)
        #expect(intent.resolve(Self.w1) == .stale)
        #expect(!intent.isCurrent(first), "the window's activation is dropped")
        #expect(intent.isCurrent(nothing))
    }

    @Test func aRecordEndingInNothingClearsWithoutAskingTheDesktopAgain() {
        // The desktop could only name the window the sink took the keyboard from, and reporting it
        // would undo the verb that asked for nothing.
        let clock = ManualScheduler()
        let intent = Self.intent(clock)
        let settled = Settlements()
        intent.onCleared = { settled.calls.append($0) }
        _ = intent.request(Self.w1)
        _ = intent.request(nil)
        clock.fire()
        #expect(settled.calls.isEmpty)
        #expect(intent.resolve(Self.w1) == .external, "the record still clears")
    }

    @Test func aRecordEndingInAWindowSettlesOnItEvenAfterNothing() {
        let clock = ManualScheduler()
        let intent = Self.intent(clock)
        let settled = Settlements()
        intent.onCleared = { settled.calls.append($0) }
        _ = intent.request(nil)
        _ = intent.request(Self.w2)
        clock.fire()
        #expect(settled.calls == [Self.w2])
    }

    @Test func eachRequestArmsExactlyOneDeadline() {
        let clock = ManualScheduler()
        let intent = Self.intent(clock)
        _ = intent.request(Self.w1)
        _ = intent.request(Self.w2)
        #expect(clock.delays == [0.5, 0.5])
    }
}
