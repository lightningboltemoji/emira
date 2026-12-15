import Foundation

public struct Point: Sendable, Equatable, Codable, CustomStringConvertible {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = Point(x: 0, y: 0)

    public func offsetBy(dx: Double, dy: Double) -> Point {
        Point(x: x + dx, y: y + dy)
    }

    public func distance(to other: Point) -> Double {
        let dx = x - other.x, dy = y - other.y
        return (dx * dx + dy * dy).squareRoot()
    }

    public var description: String { "(\(x), \(y))" }
}

public struct Size: Sendable, Equatable, Codable, CustomStringConvertible {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public static let zero = Size(width: 0, height: 0)

    public var area: Double { width * height }

    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func isClose(to other: Size, within tolerance: Double) -> Bool {
        abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }

    public var description: String { "\(width)×\(height)" }
}

public struct Rect: Sendable, Equatable, Codable, CustomStringConvertible {
    public var origin: Point
    public var size: Size

    public init(origin: Point, size: Size) {
        self.origin = origin
        self.size = size
    }

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.init(origin: Point(x: x, y: y), size: Size(width: width, height: height))
    }

    public static let zero = Rect(x: 0, y: 0, width: 0, height: 0)

    public var width: Double { size.width }
    public var height: Double { size.height }

    public var minX: Double { origin.x }
    public var minY: Double { origin.y }
    public var maxX: Double { origin.x + size.width }
    public var maxY: Double { origin.y + size.height }

    public var midX: Double { origin.x + size.width / 2 }
    public var midY: Double { origin.y + size.height / 2 }
    public var center: Point { Point(x: midX, y: midY) }

    public var area: Double { size.area }
    public var isEmpty: Bool { size.isEmpty }

    /// Half-open, as `CGRectContainsPoint` is, so adjacent columns never both claim their boundary.
    public func contains(_ p: Point) -> Bool {
        p.x >= minX && p.x < maxX && p.y >= minY && p.y < maxY
    }

    /// Rects that only share an edge don't intersect, as with `CGRectIntersectsRect`.
    public func intersects(_ other: Rect) -> Bool {
        minX < other.maxX && maxX > other.minX &&
        minY < other.maxY && maxY > other.minY
    }

    public func intersection(_ other: Rect) -> Rect? {
        let x1 = max(minX, other.minX)
        let y1 = max(minY, other.minY)
        let x2 = min(maxX, other.maxX)
        let y2 = min(maxY, other.maxY)
        guard x2 > x1, y2 > y1 else { return nil }
        return Rect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
    }

    public func overlapArea(with other: Rect) -> Double {
        intersection(other)?.area ?? 0
    }

    /// The first wins a tie; `nil` where none overlaps.
    public func largestShare(among frames: [Rect]) -> Int? {
        var best: (index: Int, area: Double)?
        for (index, frame) in frames.enumerated() {
            let area = overlapArea(with: frame)
            guard area > 0, area > best?.area ?? 0 else { continue }
            best = (index, area)
        }
        return best?.index
    }

    public func union(_ other: Rect) -> Rect {
        if isEmpty { return other }
        if other.isEmpty { return self }
        let x1 = min(minX, other.minX)
        let y1 = min(minY, other.minY)
        let x2 = max(maxX, other.maxX)
        let y2 = max(maxY, other.maxY)
        return Rect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
    }

    public func offsetBy(dx: Double, dy: Double) -> Rect {
        Rect(origin: origin.offsetBy(dx: dx, dy: dy), size: size)
    }

    public func displaced(by delta: Rect) -> Rect {
        Rect(x: minX + delta.minX, y: minY + delta.minY,
             width: width + delta.width, height: height + delta.height)
    }

    public func delta(from other: Rect) -> Rect {
        Rect(x: minX - other.minX, y: minY - other.minY,
             width: width - other.width, height: height - other.height)
    }

    /// The caller owns avoiding a collapse past zero.
    public func insetBy(dx: Double, dy: Double) -> Rect {
        Rect(x: minX + dx, y: minY + dy, width: width - 2 * dx, height: height - 2 * dy)
    }

    public func inset(by insets: EdgeInsets) -> Rect {
        Rect(x: minX + insets.left,
             y: minY + insets.top,
             width: width - insets.left - insets.right,
             height: height - insets.top - insets.bottom)
    }

    /// Origin and size rounded separately rather than by edge, so no size moves more than half a point.
    public func rounded() -> Rect {
        Rect(x: minX.rounded(), y: minY.rounded(), width: width.rounded(), height: height.rounded())
    }

    public func isClose(to other: Rect, within tolerance: Double) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance &&
            abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }

    public var description: String { "Rect(\(origin.x), \(origin.y), \(size.width)×\(size.height))" }
}

public enum Tolerance {
    /// Frames are written whole, so a point off is the app's answer and anything less is arithmetic.
    public static let placement = 0.5

    /// How far a landing may sit from its request before the writer sets it once more: within a point
    /// is the app's own rounding, which a second pass would only repeat.
    public static let landing = 1.0

    /// Two subsystems describing one window's frame, such as AX and the window list: their rounding and
    /// nothing wider. A parked nub's stagger must clear it, or two of one app's parked windows bind
    /// ambiguously.
    public static let identity = 2.0

    /// A kept still's size against its window: the rounding between AX and ScreenCaptureKit.
    public static let still = identity
}

public struct EdgeInsets: Sendable, Equatable, Codable {
    public var top: Double
    public var left: Double
    public var bottom: Double
    public var right: Double

    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    public static let zero = EdgeInsets()

    public init(uniform value: Double) {
        self.init(top: value, left: value, bottom: value, right: value)
    }
}

public struct EdgeInsetsPatch: Sendable, Equatable, Codable {
    public var top: Double?
    public var left: Double?
    public var bottom: Double?
    public var right: Double?

    public init(top: Double? = nil, left: Double? = nil, bottom: Double? = nil, right: Double? = nil) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    public var isEmpty: Bool { top == nil && left == nil && bottom == nil && right == nil }

    public func applied(to insets: EdgeInsets) -> EdgeInsets {
        EdgeInsets(top: top ?? insets.top, left: left ?? insets.left,
                   bottom: bottom ?? insets.bottom, right: right ?? insets.right)
    }
}

// Read only by the compositor, and here because it's pure.

/// A resize leaves a still of the old size, and only the app can make a new one.
public enum WindowAnimation: String, Sendable, Equatable, Codable, CaseIterable {
    /// Geometry exact, content distorted.
    case stretch
    /// Content exact, geometry incomplete: a grown window shows desktop beyond its still, and a shrunk
    /// one is cut off.
    case crop
}

extension Rect {

    /// A larger still overflows on purpose: the compositor's rounded clip cuts it, so the cut follows
    /// the window's own corner.
    public func anchoring(_ natural: Size) -> Rect {
        Rect(origin: origin, size: natural)
    }
}
