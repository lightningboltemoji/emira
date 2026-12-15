import Foundation

public struct PeekBinding: Sendable, Equatable, Codable {
    public let window: WindowId
    public let monitor: MonitorId
    public let frame: Rect

    public init(window: WindowId, monitor: MonitorId, frame: Rect) {
        self.window = window
        self.monitor = monitor
        self.frame = frame
    }
}

extension State {

    /// A dropped peek stays while its window's write onto the glass is out: taken down first, it would
    /// leave a hole until the write lands.
    public func peekBindings() -> [PeekBinding] {
        var shown = world.peeks
        for held in peeks where shown[held.window] == nil
            && world.placedOnScreen.contains(held.window) && world.inFlight[held.window] != nil {
            shown[held.window] = held
        }
        return shown.values.sorted { $0.window < $1.window }
    }
}
