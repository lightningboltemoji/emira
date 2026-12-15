import Foundation

public struct Extent: Sendable, Equatable {
    public let span: Double
    public let gap: Double

    public init(span: Double, gap: Double) {
        self.span = span
        self.gap = gap
    }

    public func resolve(_ size: PresetSize) -> Double {
        switch size {
        case .proportion(let fraction): return (span + gap) * fraction - gap
        case .fixed(let points): return points
        }
    }

    public func proportion(of points: Double) -> PresetSize? {
        guard span + gap > 0 else { return nil }
        return .proportion((points + gap) / (span + gap))
    }
}

public enum PresetSize: Sendable, Equatable, Codable {
    /// Not clamped: the caller owns any clamping.
    case proportion(Double)
    case fixed(Double)
}

public struct PresetCycle: Sendable, Equatable, Codable {
    public let presets: [PresetSize]

    public init(_ presets: [PresetSize]) {
        self.presets = presets
    }

    public var count: Int { presets.count }
    public var isEmpty: Bool { presets.isEmpty }

    public static let defaultWidths = PresetCycle([
        .proportion(1.0 / 3.0), .proportion(1.0 / 2.0), .proportion(2.0 / 3.0),
    ])

    public static let defaultHeights = PresetCycle([
        .proportion(1.0 / 3.0), .proportion(1.0 / 2.0), .proportion(2.0 / 3.0),
    ])

    /// Wraps `index` into range; an empty cycle gives the full extent.
    public func size(at index: Int) -> PresetSize {
        guard let i = normalized(index) else { return .proportion(1.0) }
        return presets[i]
    }

    public func resolved(at index: Int, in extent: Extent) -> Double {
        extent.resolve(size(at: index))
    }

    public func nextIndex(after index: Int) -> Int {
        guard let i = normalized(index) else { return 0 }
        return (i + 1) % count
    }

    /// The next rung `resolve` sets apart from `current`, or the plain next one if none is.
    public func nextIndex(after index: Int, unlike current: Double,
                          _ resolve: (PresetSize) -> Double) -> Int {
        var candidate = index
        for _ in 0..<count {
            candidate = nextIndex(after: candidate)
            if abs(resolve(size(at: candidate)) - current) > Tolerance.placement { return candidate }
        }
        return nextIndex(after: index)
    }

    public func previousIndex(before index: Int) -> Int {
        guard let i = normalized(index) else { return 0 }
        return (i - 1 + count) % count
    }

    private func normalized(_ index: Int) -> Int? {
        guard count > 0 else { return nil }
        return ((index % count) + count) % count
    }
}
