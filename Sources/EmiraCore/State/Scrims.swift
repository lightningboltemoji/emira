import Foundation

/// No frame: where a window stands is the window server's to say. Arrays of these run bottom to top.
public struct ScrimBinding: Sendable, Equatable, Codable {
    public let window: WindowId
    /// `1 − [focus] unfocused-opacity`, carried so the reducer, not the shell, decides how see-through
    /// a window looks.
    public let veil: Double

    public init(window: WindowId, veil: Double) {
        self.window = window
        self.veil = veil
    }
}

public enum ScrimChange: String, Sendable, Equatable, Codable {
    case dissolve
    /// A correction that faded would look like the window turning see-through by itself.
    case cut
}

extension State {

    /// The guard comes first because the post-pass calling this runs on every event, ticks included.
    /// Peeks count: parked, but on screen as a picture.
    public func scrimBindings() -> [MonitorId: [ScrimBinding]] {
        func clamped(_ opacity: Double) -> Double { min(max(1 - opacity, 0), 1) }
        let veil = clamped(config.unfocusedOpacity)
        // An open drawer's backdrop: the stronger of the two veils, on its display only.
        let backdrop = openDrawer.map { clamped(config.drawer(named: $0.name).backdropOpacity) } ?? 0
        guard veil > 0 || backdrop > 0, drag.subject == nil else { return [:] }

        // Focus on nothing keeps the veil where it was, or the whole strip would go see-through while
        // no managed window has the keyboard. An open drawer's windows are holes in the mask, never
        // veiled, whichever of them holds focus.
        let focused = world.focusedWindow ?? world.lastFocus
        let candidates = world.placedOnScreen.union(world.peeks.keys)
            .filter { $0 != focused && !belongsToOpenDrawer($0) }.sorted()
        guard !candidates.isEmpty else { return [:] }

        let showing = stackingOrder(of: candidates)
            .compactMap { id -> (MonitorId, ScrimBinding)? in
                guard let frame = world.windows[id]?.frame,
                      let monitor = veiling(id, at: frame) else { return nil }
                let strength = monitor == openDrawer?.monitor ? max(veil, backdrop) : veil
                guard strength > 0 else { return nil }
                return (monitor, ScrimBinding(window: id, veil: strength))
            }
        return Dictionary(grouping: showing, by: \.0).mapValues { $0.map(\.1) }
    }

    /// The window in front of a display is the one last focused there, and a window going full screen
    /// keeps the keyboard, so this is known before macOS shows it.
    public func desktopsUnderFullScreen() -> Set<MonitorId> {
        guard !world.fullScreen.isEmpty else { return [] }
        var front: [MonitorId: (window: WindowId, at: Int)] = [:]
        for (id, at) in world.focusedAt {
            guard world.isOnScreen(id) || world.fullScreen.contains(id),
                  let frame = world.shownFrame(of: id), let monitor = world.monitor(drawing: frame),
                  at > front[monitor]?.at ?? .min
            else { continue }
            front[monitor] = (id, at)
        }
        return Set(front.filter { world.fullScreen.contains($0.value.window) }.keys)
    }

    /// A window on a layout takes the display showing its workspace, not the one it stands on: a
    /// column at the edge can hang half off, its centre beyond the screen.
    private func veiling(_ id: WindowId, at frame: Rect) -> MonitorId? {
        if let pin = world.pins[id] { return pin.monitor }
        if let name = workspaces.workspace(of: id) {
            guard workspaces[name].kind == .strip else { return nil }
            return monitors.monitor(of: name)
        }
        return world.monitor(drawing: frame)
    }
}
