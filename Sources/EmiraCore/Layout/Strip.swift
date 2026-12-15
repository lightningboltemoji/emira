import Foundation

public struct Strip: Sendable, Equatable {
    public let columnWidths: [Double]
    public let gap: Double
    public let origin: Double

    public init(columnWidths: [Double], gap: Double, origin: Double = 0) {
        self.columnWidths = columnWidths
        self.gap = gap
        self.origin = origin
    }

    public var count: Int { columnWidths.count }
    public var isEmpty: Bool { columnWidths.isEmpty }

    public func leftEdge(of i: Int) -> Double {
        let clamped = min(max(i, 0), count)
        var x = origin
        for k in 0..<clamped {
            x += columnWidths[k] + gap
        }
        return x
    }

    public func span(of i: Int) -> (x: Double, width: Double) {
        guard i >= 0, i < count else { return (leftEdge(of: i), 0) }
        return (leftEdge(of: i), columnWidths[i])
    }

    public var contentWidth: Double {
        guard count > 0 else { return 0 }
        return columnWidths.reduce(0, +) + Double(count - 1) * gap
    }

    // Scroll math — offset that frames a column

    public func maxOffset(viewportWidth: Double) -> Double {
        Swift.max(origin, origin + contentWidth - viewportWidth)
    }

    public func clampOffset(_ offset: Double, viewportWidth: Double) -> Double {
        Swift.min(Swift.max(offset, origin), maxOffset(viewportWidth: viewportWidth))
    }

    public func offsetToAlignLeft(_ i: Int) -> Double {
        leftEdge(of: i)
    }

    public func offsetToCenter(_ i: Int, viewportWidth: Double) -> Double {
        let (x, w) = span(of: i)
        return x + w / 2 - viewportWidth / 2
    }

    /// The smallest scroll that shows column `i` whole, or its left edge if it can't fit. Clamped
    /// even when nothing moves, or a viewport left past the end of the strip stays stranded there.
    public func offsetToReveal(_ i: Int, viewportWidth: Double, from offset: Double) -> Double {
        let (left, width) = span(of: i)
        let right = left + width
        let framed: Double
        if width >= viewportWidth { framed = left }
        else if left < offset { framed = left }
        else if right > offset + viewportWidth { framed = right - viewportWidth }
        else { framed = offset }
        return clampOffset(framed, viewportWidth: viewportWidth)
    }

    // Visibility — which columns the viewport touches

    public func isFullyVisible(_ i: Int, viewportWidth: Double, offset: Double) -> Bool {
        let (left, width) = span(of: i)
        return left >= offset && left + width <= offset + viewportWidth
    }

    /// `leftEdge` and `maxOffset` sum the widths differently, so a viewport-wide column can leave its
    /// neighbour a rounding error over the edge.
    public static let visibilityTolerance = Tolerance.placement

    public func visibleColumnIndices(viewportWidth: Double, offset: Double) -> [Int] {
        let tol = Self.visibilityTolerance
        let viewMax = offset + viewportWidth
        var result: [Int] = []
        for i in 0..<count {
            let (left, width) = span(of: i)
            guard width > 0 else { continue }
            if left < viewMax - tol && left + width > offset + tol {
                result.append(i)
            }
        }
        return result
    }

    public func shoulderedColumnIndices(_ run: [Int]) -> [Int] {
        guard let first = run.first, let last = run.last else { return [] }
        var result = run
        if first > 0 { result.insert(first - 1, at: 0) }
        if last < count - 1 { result.append(last + 1) }
        return result
    }

    // Magnets — the rests a driven scroll settles on

    /// Every offset that puts a column edge flush with a viewport edge. Both edges, or a column
    /// wider than the viewport has an unreachable right half. `centered` takes the centres instead,
    /// unclamped like `offsetToCenter`: at the ends, honouring a centre shows space past the strip.
    public func magnetOffsets(viewportWidth: Double, centered: Bool) -> [Double] {
        guard count > 0 else { return [] }
        var candidates: [Double] = []
        for i in 0..<count {
            guard !centered else {
                candidates.append(offsetToCenter(i, viewportWidth: viewportWidth))
                continue
            }
            let (x, width) = span(of: i)
            candidates.append(clampOffset(x, viewportWidth: viewportWidth))
            candidates.append(clampOffset(x + width - viewportWidth, viewportWidth: viewportWidth))
        }
        return candidates.sorted().reduce(into: []) { kept, candidate in
            guard let last = kept.last else { return kept.append(candidate) }
            if candidate - last > Self.visibilityTolerance { kept.append(candidate) }
        }
    }

    /// An exact tie goes forward, as `Monitors` breaks a tie between workspaces.
    public func magnetOffset(nearest offset: Double, viewportWidth: Double, centered: Bool) -> Double {
        let candidates = magnetOffsets(viewportWidth: viewportWidth, centered: centered)
        guard var best = candidates.first else {
            return clampOffset(offset, viewportWidth: viewportWidth)
        }
        for candidate in candidates.dropFirst()
        where abs(candidate - offset) <= abs(best - offset) { best = candidate }
        return best
    }

    // Detents — the edge a resize catches on

    /// How far column `i`'s width may travel before a viewport edge crosses a column edge, or `nil`
    /// where neither does. An edge already flush doesn't count: a second press passes that notch.
    public func resizeDetent(ofColumn i: Int, growing: Bool, viewportWidth: Double, offset: Double,
                             centered: Bool) -> Double? {
        guard i >= 0, i < count else { return nil }
        let viewMax = offset + viewportWidth
        // Each viewport edge sweeps one kind of column edge: the right the right edges of the columns
        // that move, the left the left edges of those that don't. A far edge meeting a near one is a
        // whole column gone, not a place to stop a press.
        let rights = (i..<count).map { leftEdge(of: $0) + columnWidths[$0] }
        let lefts = (0...i).map { leftEdge(of: $0) }
        let right = Self.crossing(rights, from: viewMax, ascending: !growing)
        let left = Self.crossing(lefts, from: offset, ascending: growing)

        // Centred, the viewport moves half as far as the width, so the nearer notch is twice as far.
        guard !centered else { return [right, left].compactMap { $0 }.min().map { 2 * $0 } }

        // Uncentred, the reveal is the minimal scroll, so the edges sweep in turn: the viewport stays
        // still until the column's right edge reaches it (growing) or the strip's end leaves it
        // (shrinking), `drag` away, and from there only the left edge crosses anything.
        let drag = growing ? viewMax - (leftEdge(of: i) + columnWidths[i])
                           : maxOffset(viewportWidth: viewportWidth) - offset
        return [right, left.map { drag + $0 }]
            .compactMap { $0 }
            .filter { $0 > Self.visibilityTolerance }   // an edge a stale offset is already past
            .min()
    }

    /// `edges` is ascending. An edge the bound already sits on, within `visibilityTolerance`, isn't
    /// ahead of it: a detent lands exactly on its edge and has to be left again.
    private static func crossing(_ edges: [Double], from at: Double, ascending: Bool) -> Double? {
        let edge = ascending ? edges.first(where: { $0 > at + visibilityTolerance })
                             : edges.last(where: { $0 < at - visibilityTolerance })
        return edge.map { abs($0 - at) }
    }
}
