import Foundation

public enum HoistState: String, Sendable, Equatable, Codable {
    case covered
    case standby
}

public struct HoistBinding: Sendable, Equatable, Codable {
    public let window: WindowId
    /// Stills are filmed at their screen's backing scale.
    public let monitor: MonitorId
    /// Where the real window is, never a frame emira computed.
    public let frame: Rect
    public let state: HoistState

    public init(window: WindowId, monitor: MonitorId, frame: Rect,
                state: HoistState = .covered) {
        self.window = window
        self.monitor = monitor
        self.frame = frame
        self.state = state
    }
}

/// macOS's window order, reconstructed from focus reports: an app ranks by its windows' latest focus,
/// and within an app the last focused is on top. It errs only toward "not covered", which leaves a
/// float alone.
struct StackOrder {
    private let apps: [String: Int]
    private let world: World

    init(_ world: World) {
        var apps: [String: Int] = [:]
        for (id, at) in world.focusedAt {
            guard let window = world.windows[id] else { continue }
            apps[window.bundleId] = max(apps[window.bundleId] ?? 0, at)
        }
        self.apps = apps
        self.world = world
    }

    func rank(of id: WindowId) -> (app: Int, window: Int) {
        guard let window = world.windows[id] else { return (0, 0) }
        return (apps[window.bundleId] ?? 0, world.focusedAt[id] ?? 0)
    }

    func isInFront(_ a: WindowId, of b: WindowId) -> Bool {
        let (x, y) = (rank(of: a), rank(of: b))
        return x.app == y.app ? x.window > y.window : x.app > y.app
    }
}

extension State {

    /// The id breaks the one tie `StackOrder` can be handed: two windows nothing has focused.
    public func stackingOrder(of ids: [WindowId]) -> [WindowId] {
        let order = StackOrder(world)
        return ids.sorted { lower, upper in
            if order.isInFront(upper, of: lower) { return true }
            if order.isInFront(lower, of: upper) { return false }
            return lower < upper
        }
    }

    /// Bottom to top. Cheap with nothing floated by choice, since the post-pass calling this runs on
    /// every event, ticks included.
    public func hoistBindings() -> [HoistBinding] {
        // Only floats the user chose, and usually there are none.
        guard world.floating.values.contains(true) else { return [] }

        // A drawer stands over a display's floats by design, so none is drawn back over it, and its own
        // floats stand over it already.
        let drawn = displaysUnderDrawers()
        let candidates = world.windows.values
            .filter { world.isFloatedByChoice($0.id) && world.isOnScreen($0.id) }
            .filter { drawn.isEmpty || world.monitor(drawing: $0.frame).map(drawn.contains) != true }
            .map(\.id)
            .sorted()                                   // deterministic before anything orders it
        guard !candidates.isEmpty else { return [] }

        let order = StackOrder(world)
        let frames = Dictionary(uniqueKeysWithValues: candidates.compactMap { id in
            world.windows[id].map { (id, $0.frame) }
        })

        // Covered: by a window emira put on the glass, in front of the float, over the same pixels.
        var hoisted = Set(candidates.filter { float in
            guard let frame = frames[float] else { return false }
            return world.placedOnScreen.contains { placed in
                // Not a drawer: one closing takes its window away, and one open suppresses the hoist.
                guard world.drawer(holding: placed) == nil,
                      let over = world.windows[placed]?.frame, over.intersects(frame) else { return false }
                return order.isInFront(placed, of: float)
            }
        })

        // A hoisted float is drawn over every real window, including a float truly in front of it, so a
        // float above a hoisted one and overlapping it is hoisted too, transitively.
        while true {
            let next = candidates.filter { above in
                guard !hoisted.contains(above), let frame = frames[above] else { return false }
                return hoisted.contains { below in
                    guard let under = frames[below], under.intersects(frame) else { return false }
                    return order.isInFront(above, of: below)
                }
            }
            if next.isEmpty { break }
            hoisted.formUnion(next)
        }

        // Every float on screen, not every float something could cover: that set changes as the strip
        // scrolls, and each change costs a film.
        return candidates
            .compactMap { id -> HoistBinding? in
                guard let frame = frames[id],
                      let monitor = world.monitor(drawing: frame) else { return nil }
                return HoistBinding(window: id, monitor: monitor, frame: frame,
                                    state: hoisted.contains(id) ? .covered : .standby)
            }
            .sorted { a, b in
                order.isInFront(b.window, of: a.window)
                    || (!order.isInFront(a.window, of: b.window) && a.window < b.window)
            }
    }
}
