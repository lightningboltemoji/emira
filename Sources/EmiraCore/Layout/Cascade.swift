import Foundation

// The pile emira leaves every window in when it quits, since a parked window can't survive the
// daemon. Each window lies inside the one before it, so z-order is load-bearing: a window drawn
// above a later one hides it completely.

public enum Cascade {

    public static let fraction: Double = 0.75

    /// A title bar's worth, so every buried window has a band to grab.
    public static let stagger: Double = 30

    /// The innermost window's floor: a stack too deep for `stagger` shrinks the step instead.
    public static let minimumSize = Size(width: 480, height: 320)

    public static func region(in area: Rect, fraction: Double = fraction) -> Rect {
        area.insetBy(dx: area.width * (1 - fraction) / 2,
                     dy: area.height * (1 - fraction) / 2)
    }

    public static func frames(count: Int, in area: Rect,
                              stagger: Double = stagger,
                              fraction: Double = fraction,
                              minimum: Size = minimumSize) -> [Rect] {
        guard count > 0 else { return [] }
        let region = Cascade.region(in: area, fraction: fraction)
        guard count > 1 else { return [region] }

        let room = min(max(0, region.width - minimum.width),
                       max(0, region.height - minimum.height))
        let step = min(stagger, room / Double(count - 1))

        return (0..<count).map { index in
            let offset = Double(index) * step
            return Rect(x: region.minX + offset, y: region.minY + offset,
                        width: region.width - offset, height: region.height - offset)
        }
    }
}

extension State {

    /// Floats are left where they are: emira never placed them. Cross-app z-order is best effort,
    /// since `raise` is `AXRaise`, which orders a window only within its own app.
    public func cascadeEffects() -> [Effect] {
        guard let metrics = metrics() else { return [] }
        let ordered = cascadeOrder()
        guard let top = ordered.last else { return [] }

        let frames = Cascade.frames(count: ordered.count, in: metrics.workingArea)
        var effects: [Effect] = zip(ordered, frames).map { .setFrame($0, $1) }
        effects += ordered.map { Effect.raise($0) }
        effects.append(.focus(top))
        return effects
    }

    /// Back to front: the focused window last, since the last is the smallest and drawn on top.
    private func cascadeOrder() -> [WindowId] {
        let ids = workspaces.windowIds(inPlacementOrder: monitors.shownWorkspaces)
            + world.pins.keys.sorted()
            + world.drawers.keys.sorted().compactMap { world.drawers[$0] }
        guard let focused = world.focusedWindow, ids.contains(focused) else { return ids }
        return ids.filter { $0 != focused } + [focused]
    }
}
