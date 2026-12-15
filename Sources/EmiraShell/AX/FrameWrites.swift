import EmiraCore
import Foundation

/// The windows the truth plane is writing a frame to. One per daemon, shared like `FocusIntent`.
@MainActor
public final class FrameWrites {

    /// Writes out per window. A count, because a second batch can name a window before the first lands.
    private var inFlight: [WindowId: Int] = [:]

    /// Told as each group goes out: what it moves reaches the window server whenever its app chooses, and
    /// a plane masked against that server has to be reading when it does.
    public var onBegin: (@MainActor () -> Void)?

    /// The echoes a write provoked were dropped, so its read-back is the one frame of the window anybody
    /// saw across the write.
    public var onLanded: (@MainActor (WindowId, Rect) -> Void)?

    public init() {}

    public func begin(_ ids: [WindowId]) {
        for id in ids { inFlight[id, default: 0] += 1 }
        onBegin?()
    }

    public func end(_ ids: [WindowId]) {
        for id in ids {
            guard let count = inFlight[id] else { continue }
            inFlight[id] = count > 1 ? count - 1 : nil
        }
    }

    public func landed(_ id: WindowId, at frame: Rect) {
        onLanded?(id, frame)
    }

    public func isWriting(_ id: WindowId) -> Bool { inFlight[id] != nil }

    public var isActive: Bool { !inFlight.isEmpty }
}
