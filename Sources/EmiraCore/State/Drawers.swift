import Foundation

/// The one open drawer. Nothing else enforces that there is at most one: opening takes focus, and focus
/// leaving a drawer closes it.
public struct OpenDrawer: Sendable, Equatable, Codable {
    public let name: String
    public let monitor: MonitorId
    /// What opening took focus from, which a close by command or by the window going away hands back.
    public let returnFocus: WindowId?

    public init(name: String, monitor: MonitorId, returnFocus: WindowId?) {
        self.name = name
        self.monitor = monitor
        self.returnFocus = returnFocus
    }
}

extension State {

    /// Far enough past the display's edge that a stand-in's shadow has gone with it.
    static let stowMargin: Double = 80

    /// The least a drawer keeps of each axis however much padding it's given.
    static let minimumDrawerExtent: Double = 100

    public var openDrawerWindow: WindowId? {
        openDrawer.flatMap { world.drawers[$0.name] }
    }

    /// The working area less the drawer's padding: pins and outer gaps play no part, since a drawer
    /// stands over both.
    public func drawerFrame(_ name: String, on monitor: MonitorId) -> Rect? {
        guard let area = world.monitor(monitor)?.workingArea else { return nil }
        var insets = config.drawer(named: name).padding.insets(within: area)
        // Padding that would eat the axis gives way in proportion, so the drawer keeps its place.
        func fit(_ low: inout Double, _ high: inout Double, extent: Double) {
            let room = extent - Self.minimumDrawerExtent
            guard low + high > room, low + high > 0 else { return }
            let scale = max(room, 0) / (low + high)
            low *= scale
            high *= scale
        }
        fit(&insets.left, &insets.right, extent: area.width)
        fit(&insets.top, &insets.bottom, extent: area.height)
        return area.inset(by: insets).rounded()
    }

    /// Where a drawer's window is put: its frame, or centred on it at the size its app insisted on, kept
    /// on the display.
    public func drawerTarget(_ name: String, _ id: WindowId, on monitor: MonitorId) -> Rect? {
        guard let frame = drawerFrame(name, on: monitor) else { return nil }
        guard let answer = world.corrections[id],
              answer.wanted.isClose(to: frame.size, within: Tolerance.placement),
              let area = world.monitor(monitor)?.workingArea else { return frame }
        let size = answer.actual
        func clamp(_ origin: Double, _ length: Double, _ low: Double, _ high: Double) -> Double {
            length >= high - low ? low : min(max(origin, low), high - length)
        }
        return Rect(x: clamp(frame.midX - size.width / 2, size.width, area.minX, area.maxX),
                    y: clamp(frame.midY - size.height / 2, size.height, area.minY, area.maxY),
                    width: size.width, height: size.height).rounded()
    }

    /// The frame slid past the display edge it's nearest to, which it slides in from and out to. A tie
    /// rises from the bottom.
    public func stowedFrame(_ name: String, on monitor: MonitorId) -> Rect? {
        guard let record = world.monitor(monitor), let frame = drawerFrame(name, on: monitor) else {
            return nil
        }
        let area = record.workingArea
        let display = record.frame
        let margin = Self.stowMargin
        // In tie order: the first of the nearest wins.
        let edges: [(distance: Double, stowed: Rect)] = [
            (area.maxY - frame.maxY, frame.offsetBy(dx: 0, dy: display.maxY - frame.minY + margin)),
            (area.maxX - frame.maxX, frame.offsetBy(dx: display.maxX - frame.minX + margin, dy: 0)),
            (frame.minX - area.minX, frame.offsetBy(dx: display.minX - frame.maxX - margin, dy: 0)),
            (frame.minY - area.minY, frame.offsetBy(dx: 0, dy: display.minY - frame.maxY - margin)),
        ]
        let nearest = edges.map(\.distance).min() ?? 0
        return edges.first { $0.distance <= nearest + Tolerance.placement }?.stowed
    }

    /// Where `monitor`'s cover draws a drawer's window at rest: in the open drawer, wherever that is, so
    /// two covers draw one journey between displays, or else stowed off this display.
    public func drawerPresentation(of id: WindowId, on monitor: MonitorId) -> Rect? {
        guard let name = world.drawer(holding: id) else { return nil }
        if let open = openDrawer, open.name == name {
            return drawerTarget(name, id, on: open.monitor)
        }
        return stowedFrame(name, on: monitor)
    }

    /// The open drawer's window, or a float opened out of it, however deep.
    public func belongsToOpenDrawer(_ id: WindowId?) -> Bool {
        guard let id, let window = openDrawerWindow else { return false }
        return world.opened(id, outOf: window)
    }

    /// The display a window is drawn on, by what holds it before where it stands.
    public func display(showing id: WindowId) -> MonitorId? {
        if let pin = world.pins[id] { return pin.monitor }
        if let name = workspaces.workspace(of: id) { return monitors.monitor(of: name) }
        if let open = openDrawer, world.drawers[open.name] == id { return open.monitor }
        return world.windows[id].flatMap { world.monitor(drawing: $0.frame) }
    }

    /// Where a drawer is open, or a cover is still drawing one: no float there is hoisted over it.
    func displaysUnderDrawers() -> Set<MonitorId> {
        var displays = Set(openDrawer.map { [$0.monitor] } ?? [])
        guard !world.drawers.isEmpty else { return displays }
        let held = Set(world.drawers.values)
        for monitor in motion.transitioningMonitors
        where motion.transition(of: monitor)?.windows.contains(where: held.contains) == true {
            displays.insert(monitor)
        }
        return displays
    }
}
