import Foundation
import EmiraCore
import EmiraProtocol

@MainActor
public final class DesktopPublisher {

    public weak var watchers: (any Watchers)?

    private let names: GuideNames
    private var last: DesktopStatus?

    public init(names: GuideNames) {
        self.names = names
    }

    public func stateChanged(_ state: State) {
        guard let watchers, watchers.isWatched(.desktop) else {
            last = nil
            return
        }
        let next = status(of: state)
        guard next != last else { return }
        last = next
        if let reply = Self.reply(next) { watchers.broadcast(reply, to: .desktop) }
    }

    /// The first line a new watcher is sent, which every other watcher already has: the socket's hop to
    /// main lands between drains.
    public func snapshot(_ state: State) -> Reply {
        let now = status(of: state)
        last = now
        return Self.reply(now) ?? .failed(.internalError("could not encode the desktop"))
    }

    private func status(of state: State) -> DesktopStatus {
        DesktopStatus(state: state, name: { names.name(for: $0) })
    }

    private static func reply(_ status: DesktopStatus) -> Reply? {
        (try? status.json()).map(Reply.desktop(json:))
    }
}
