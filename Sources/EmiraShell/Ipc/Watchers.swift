import EmiraCore
import EmiraProtocol

public protocol Watchers: AnyObject, Sendable {
    func isWatched(_ stream: WatchStream) -> Bool
    /// Returns at once: the writing is the watchers' own.
    func broadcast(_ reply: Reply, to stream: WatchStream)
}
