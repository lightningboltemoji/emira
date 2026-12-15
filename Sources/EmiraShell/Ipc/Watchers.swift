import EmiraCore
import EmiraProtocol

/// Whoever is listening to a `watch` stream: whether anyone is, and a way to reach them all. One per
/// stream, because the two run at different rates and a reader of one never wants the other's lines.
/// `SocketServer` is the real one; a test records what it was handed.
public protocol Watchers: AnyObject, Sendable {
    func isWatched(_ stream: WatchStream) -> Bool
    /// Hand every watcher of `stream` this reply. Returns at once; the writing is the watchers' own.
    func broadcast(_ reply: Reply, to stream: WatchStream)
}
