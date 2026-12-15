import Foundation
import EmiraCore
import EmiraProtocol

// `watch presentation`'s other half: asked after every presentation run (`CompositingExecutor
// .onPresented`) what the covers draw, it diffs that against the last line and hands a new one to every
// watcher of the stream. `DesktopPublisher`'s shape at the presentation plane's rate — one line a frame
// while a cover is up, then one empty line as it comes down, then nothing — and with nobody watching it
// builds nothing at all, which is every frame of every transition for a user with no bar that asks.

/// Publishes `PresentationStatus` to the watchers whenever what the covers draw changes.
@MainActor
public final class PresentationPublisher {

    /// Set once the server exists, since the server's handler is what answers a `watch` from here.
    public weak var watchers: (any Watchers)?

    /// What the covers draw now — `CoverPlane.drawn`.
    private let drawn: @MainActor () -> [DrawnWindow]
    /// The window server's number for a window, or `nil` for one it has not been joined to. Such a
    /// window is left out: a reader has nothing to match it against.
    private let number: @MainActor (WindowId) -> UInt32?
    /// The line every watcher has, or `nil` while there are none.
    private var last: PresentationStatus?

    public init(drawn: @escaping @MainActor () -> [DrawnWindow],
                number: @escaping @MainActor (WindowId) -> UInt32?) {
        self.drawn = drawn
        self.number = number
    }

    /// A presentation run has finished.
    public func presented() {
        guard let watchers, watchers.isWatched(.presentation) else {
            last = nil
            return
        }
        let next = status()
        guard next != last else { return }
        last = next
        if let reply = Self.reply(next) { watchers.broadcast(reply, to: .presentation) }
    }

    /// The first line a new watcher is sent: what is drawn now, and so what every other watcher has.
    public func snapshot() -> Reply {
        let now = status()
        last = now
        return Self.reply(now) ?? .failed(.internalError("could not encode the presentation"))
    }

    private func status() -> PresentationStatus {
        PresentationStatus(windows: drawn().compactMap { window in
            number(window.window).map { number in
                PresentationStatus.Window(
                    number: number,
                    bounds: .init(x: window.frame.minX, y: window.frame.minY,
                                  width: window.frame.width, height: window.frame.height),
                    alpha: min(max(window.opacity, 0), 1), focused: window.focused,
                    cornerRadius: window.cornerRadius)
            }
        })
    }

    private static func reply(_ status: PresentationStatus) -> Reply? {
        (try? status.json()).map(Reply.presentation(json:))
    }
}
