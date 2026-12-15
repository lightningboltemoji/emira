import Foundation

public enum WindowHeight: Sendable, Equatable, Codable {
    case auto
    case preset(PresetSize)
}

/// What a window answered about its height, with the direction a bare number would lose: offered
/// 400, one that answered 500 must be given 500, and one that answered 200 held at 200.
public enum HeightBound: Sendable, Equatable, Codable {
    case atLeast(Double)
    case atMost(Double)

    /// The height to hold this window at instead of `share`, if its answer rules `share` out.
    func ruling(outOf share: Double) -> Double? {
        switch self {
        case .atLeast(let floor):  return floor > share ? floor : nil
        case .atMost(let ceiling): return ceiling < share ? ceiling : nil
        }
    }
}

public struct Column: Sendable, Equatable {
    public let frame: Rect
    public let windowHeights: [WindowHeight]
    public let gap: Double
    /// 1:1 with `windowHeights`; short or absent means unbounded. Not a `WindowHeight` case: autos
    /// honour a bound, but a preset is the user's and is left alone.
    public let heightBounds: [HeightBound?]

    public init(frame: Rect, windowHeights: [WindowHeight], gap: Double,
                heightBounds: [HeightBound?] = []) {
        self.frame = frame
        self.windowHeights = windowHeights
        self.gap = gap
        self.heightBounds = heightBounds
    }

    public var count: Int { windowHeights.count }
    public var isEmpty: Bool { windowHeights.isEmpty }

    var extent: Extent { Extent(span: frame.height, gap: gap) }

    /// Bounds are water-filled both ways: an auto whose bound rules its share out takes the bound,
    /// and the rest share again what's left, which a ceiling grows and a floor shrinks.
    public func resolvedHeights() -> [Double] {
        guard count > 0 else { return [] }
        let totalGap = Double(count - 1) * gap
        var heights = [Double](repeating: 0, count: count)
        var isAuto = [Bool](repeating: false, count: count)
        var fixedSum = 0.0

        for (i, h) in windowHeights.enumerated() {
            switch h {
            case .auto:
                isAuto[i] = true
            case .preset(let size):
                heights[i] = extent.resolve(size)
                fixedSum += heights[i]
            }
        }

        while true {
            let autoCount = isAuto.filter { $0 }.count
            let share = autoCount > 0 ? max((frame.height - totalGap - fixedSum) / Double(autoCount), 0) : 0
            guard let (index, bound) = isAuto.indices.lazy.compactMap({ i -> (Int, Double)? in
                guard isAuto[i], let pinned = self.heightBound(at: i)?.ruling(outOf: share)
                else { return nil }
                return (i, pinned)
            }).first else {
                for i in isAuto.indices where isAuto[i] { heights[i] = share }
                return heights
            }
            heights[index] = bound
            fixedSum += bound
            isAuto[index] = false
        }
    }

    private func heightBound(at i: Int) -> HeightBound? {
        heightBounds.indices.contains(i) ? heightBounds[i] : nil
    }

    public func windowFrames() -> [Rect] {
        let heights = resolvedHeights()
        var result: [Rect] = []
        result.reserveCapacity(heights.count)
        var y = frame.minY
        for h in heights {
            result.append(Rect(x: frame.minX, y: y, width: frame.width, height: h))
            y += h + gap
        }
        return result
    }

    public func frame(of i: Int) -> Rect? {
        let frames = windowFrames()
        return frames.indices.contains(i) ? frames[i] : nil
    }

    public var contentHeight: Double {
        guard count > 0 else { return 0 }
        return resolvedHeights().reduce(0, +) + Double(count - 1) * gap
    }
}
