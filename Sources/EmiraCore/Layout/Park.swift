import Foundation

public struct ParkingLot: Sendable, Equatable {
    /// The working area, not the content area: a slot inset by the outer gap would poke a window a
    /// margin's width in.
    public let frame: Rect
    public let visibleSliver: Double
    public let visibleChrome: Double
    /// Must clear `Tolerance.identity`, or two parked windows of one app can't be told apart at
    /// rebind: they share a `minX`, so height is all that separates them.
    public let stagger: Double
    /// Clears `Tolerance.identity` for the same reason as `stagger`, and no more, since `x` is the
    /// axis the user sees.
    public let laneStep: Double

    public init(frame: Rect, visibleSliver: Double = 1, visibleChrome: Double = 40,
                stagger: Double = 8, laneStep: Double = 4) {
        self.frame = frame
        self.visibleSliver = visibleSliver
        self.visibleChrome = visibleChrome
        self.stagger = stagger
        self.laneStep = laneStep
    }

    public init?(among monitors: [MonitorState]) {
        // A display this one covers is a mirror, or this one.
        func isClear(_ monitor: MonitorState) -> Bool {
            let lot = ParkingLot(frame: monitor.workingArea)
            return monitors.allSatisfy { monitor.frame.covers($0.frame) || lot.clears($0.frame) }
        }
        func rank(_ monitor: MonitorState) -> (Int, Int, Double, Double) {
            (isClear(monitor) ? 1 : 0, monitor.isMain ? 1 : 0,
             monitor.workingArea.maxX, monitor.workingArea.maxY)
        }
        // `max(by:)` keeps the first of equal ranks, so the answer is stable across a re-report.
        guard let best = monitors.max(by: { rank($0) < rank($1) }) else { return nil }
        self.init(frame: best.workingArea)
    }

    /// A body hangs off to the bottom right and the tallest row starts at the lot's top, so it
    /// reaches any display right of the nub's left edge that isn't wholly above the lot.
    public func clears(_ display: Rect) -> Bool {
        display.maxX <= frame.maxX - visibleSliver || display.maxY <= frame.minY
    }

    /// As many as fit: wrapping to a new lane costs width the user can see.
    private var rowsPerLane: Int {
        max(Int(((frame.height - visibleChrome) / stagger).rounded(.down)) + 1, 1)
    }

    /// The first ordinal from `ordinal`, within its lane, whose row shows at least `chrome` of a
    /// window. Ordinals only move forward, so a run stays unique. The floor rounds up onto the
    /// stagger lattice, so slots stay distinct, and one past the last row takes the tallest.
    public func ordinal(atLeast ordinal: Int, clearing chrome: Double) -> Int {
        let n = max(ordinal, 0)
        let rows = rowsPerLane
        let needed = min(max(Int(((chrome - visibleChrome) / stagger).rounded(.up)), 0), rows - 1)
        let (lane, row) = (n / rows, n % rows)
        return needed <= row ? n : lane * rows + needed
    }

    public func slot(ordinal: Int, size: Size) -> Rect {
        let n = max(ordinal, 0)
        let rows = rowsPerLane
        let lane = n / rows
        let row = n % rows
        let pokeX = visibleSliver + Double(lane) * laneStep
        let x = frame.maxX - pokeX
        let pokeY = visibleChrome + Double(row) * stagger
        let y = frame.maxY - pokeY
        return Rect(x: x, y: y, width: size.width, height: size.height)
    }
}

private extension Rect {
    func covers(_ other: Rect) -> Bool {
        other.minX >= minX && other.minY >= minY && other.maxX <= maxX && other.maxY <= maxY
    }
}
