import Foundation

public struct Pointer: Sendable, Equatable, Codable {

    /// Held until the reveal carrying it reaches where the cursor will land
    /// (`Engine.revealHasReached`), not until the transition closes. Newest wins.
    public var pendingWarp: WindowId?

    /// An intent: no public API reports cursor visibility, and an app activating discards a
    /// background hide, so `Event.appActivated` re-asserts it.
    public var isCursorHidden: Bool

    public init(pendingWarp: WindowId? = nil, isCursorHidden: Bool = false) {
        self.pendingWarp = pendingWarp
        self.isCursorHidden = isCursorHidden
    }
}
