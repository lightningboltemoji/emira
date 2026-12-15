import Foundation

public struct Tarp: Sendable, Equatable, Codable {
    /// Carried so the shell forms no second opinion on which corner the nubs are in.
    public let lot: Rect
    public let slots: [WindowId: Rect]
    /// The window macOS draws the key window's shadow around, where emira manages it.
    public let focused: WindowId?

    public init(lot: Rect, slots: [WindowId: Rect], focused: WindowId?) {
        self.lot = lot
        self.slots = slots
        self.focused = focused
    }
}

extension State {

    /// Keyed by the lot's display. Empty while a window is in the hand: a tarp is cut once per set,
    /// and a window dragged across the corner would pass under it.
    public func tarp() -> [MonitorId: Tarp] {
        guard drag.subject == nil, !world.parkedSlots.isEmpty,
              let lot = ParkingLot(among: world.monitors)?.frame,
              let monitor = world.monitors.first(where: { $0.workingArea == lot })?.id
                  ?? world.monitor(at: lot.center)
        else { return [:] }
        return [monitor: Tarp(lot: lot, slots: world.parkedSlots, focused: world.focusedWindow)]
    }
}
