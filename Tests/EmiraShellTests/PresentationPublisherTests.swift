import Foundation
import Testing
import EmiraCore
import EmiraProtocol
@testable import EmiraShell

// What `watch presentation` says, a line at a time: the covers' windows in the window server's terms,
// nothing for nobody, and one line per change rather than per frame. The socket that carries the lines
// is `WatchStreamTests`; the covers that answer `drawn` are `CompositorTests`.

/// A stand-in for the socket server that keeps each presentation line it is handed, decoded.
final class PresentationWatchers: Watchers, @unchecked Sendable {
    var isWatched = true
    var lines: [PresentationStatus] = []

    func isWatched(_ stream: WatchStream) -> Bool { stream == .presentation && isWatched }

    func broadcast(_ reply: Reply, to stream: WatchStream) {
        guard stream == .presentation, case .presentation(let json) = reply.outcome,
              let status = try? JSONDecoder().decode(PresentationStatus.self, from: Data(json.utf8)) else {
            Issue.record("broadcast something other than the presentation: \(reply.outcome)")
            return
        }
        lines.append(status)
    }
}

@Suite @MainActor struct PresentationPublisherTests {

    /// A publisher over a plane whose drawing the test sets, with window `n` numbered `100 + n` — except
    /// window 9, which the window server has never been joined to.
    final class Plane {
        var drawn: [DrawnWindow] = []
    }

    static func publisher(_ plane: Plane, _ watchers: PresentationWatchers) -> PresentationPublisher {
        let publisher = PresentationPublisher(drawn: { plane.drawn },
                                              number: { $0 == WindowId(9) ? nil : UInt32(100 + $0.raw) })
        publisher.watchers = watchers
        return publisher
    }

    static func window(_ id: UInt64, x: Double = 0, opacity: Double = 1,
                       focused: Bool = false) -> DrawnWindow {
        DrawnWindow(window: WindowId(id), frame: Rect(x: x, y: 40, width: 800, height: 600),
                    opacity: opacity, focused: focused, cornerRadius: 12)
    }

    @Test func nobodyListeningIsSentNothing() {
        let plane = Plane()
        let watchers = PresentationWatchers()
        watchers.isWatched = false
        let publisher = Self.publisher(plane, watchers)

        plane.drawn = [Self.window(1)]
        publisher.presented()
        #expect(watchers.lines.isEmpty)
    }

    /// A frame that moved nothing is no line: a cover holding still for an AX set after its motion is
    /// over costs a reader nothing.
    @Test func aLineIsSentPerChangeNotPerFrame() {
        let plane = Plane()
        let watchers = PresentationWatchers()
        let publisher = Self.publisher(plane, watchers)

        plane.drawn = [Self.window(1, x: 10)]
        publisher.presented()
        publisher.presented()
        plane.drawn = [Self.window(1, x: 20)]
        publisher.presented()
        plane.drawn = []
        publisher.presented()
        publisher.presented()

        #expect(watchers.lines.map { $0.windows.map(\.bounds.x) } == [[10], [20], []])
    }

    /// The window server's terms: its number for the window, its bounds, an alpha it would recognise. A
    /// window with no number has nothing for a reader to match, so it is left out rather than guessed.
    @Test func eachWindowIsSpelledInTheWindowServersTerms() throws {
        let plane = Plane()
        let watchers = PresentationWatchers()
        let publisher = Self.publisher(plane, watchers)

        plane.drawn = [Self.window(1, x: 5, opacity: 0.25, focused: true), Self.window(9),
                       Self.window(2, opacity: 1.5)]
        publisher.presented()

        let line = try #require(watchers.lines.last)
        #expect(line.version == PresentationStatus.currentVersion)
        #expect(line.windows == [
            .init(number: 101, bounds: .init(x: 5, y: 40, width: 800, height: 600), alpha: 0.25,
                  focused: true, cornerRadius: 12),
            .init(number: 102, bounds: .init(x: 0, y: 40, width: 800, height: 600), alpha: 1,
                  focused: false, cornerRadius: 12),
        ])
    }

    /// A watcher joining mid-transition is sent the frame on the glass, and then only what changes.
    @Test func aNewWatcherIsSentWhatIsDrawnNow() throws {
        let plane = Plane()
        let watchers = PresentationWatchers()
        let publisher = Self.publisher(plane, watchers)
        plane.drawn = [Self.window(1, x: 30)]

        guard case .presentation(let json) = publisher.snapshot().outcome else {
            Issue.record("the snapshot is not a presentation line")
            return
        }
        let first = try JSONDecoder().decode(PresentationStatus.self, from: Data(json.utf8))
        #expect(first.windows.map(\.bounds.x) == [30])
        publisher.presented()
        #expect(watchers.lines.isEmpty)
    }

    /// A pinch scales the strip about the display's centre, and a stand-in is drawn where that puts it.
    @Test func aScaledLayerIsDrawnWhereTheScaleTakesIt() {
        let display = Rect(x: 0, y: 0, width: 1600, height: 1000)
        let window = Rect(x: 100, y: 50, width: 600, height: 400)

        #expect(window.scaled(by: 1, about: display.center) == window)
        #expect(window.scaled(by: 0.9, about: display.center)
                == Rect(x: 170, y: 95, width: 540, height: 360))
        // A window on a second display, to the right of the first: still about *its* display's centre.
        let second = Rect(x: 1600, y: 0, width: 1600, height: 1000)
        #expect(Rect(x: 2400, y: 500, width: 0, height: 0).scaled(by: 0.5, about: second.center)
                == Rect(x: 2400, y: 500, width: 0, height: 0))
    }
}
