import Foundation
import EmiraCore
import EmiraProtocol

@MainActor
public final class PresentationPublisher {

    public weak var watchers: (any Watchers)?

    private let drawn: @MainActor () -> [DrawnWindow]
    /// A window with no number is left out: a reader has nothing to match it against.
    private let number: @MainActor (WindowId) -> UInt32?
    private var last: PresentationStatus?

    public init(drawn: @escaping @MainActor () -> [DrawnWindow],
                number: @escaping @MainActor (WindowId) -> UInt32?) {
        self.drawn = drawn
        self.number = number
    }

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
