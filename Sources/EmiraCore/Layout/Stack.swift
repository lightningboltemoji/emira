import Foundation

public enum Stack {

    public static let stagger: Double = 30

    /// Below this the stagger compresses instead of the tiles shrinking.
    public static let minimumSize = Size(width: 480, height: 320)

    /// Must clear `Tolerance.identity`: the tiles are all one size, so two closer than that are two
    /// windows nothing can tell apart.
    public static let minimumStagger: Double = 8

    public static func step(count: Int, in region: Rect,
                            stagger: Double = stagger,
                            minimum: Size = minimumSize) -> Double {
        guard count > 1 else { return stagger }
        let room = min(max(0, region.width - minimum.width),
                       max(0, region.height - minimum.height))
        return max(min(stagger, room / Double(count - 1)), minimumStagger)
    }

    public static func size(count: Int, in region: Rect,
                            stagger: Double = stagger,
                            minimum: Size = minimumSize) -> Size {
        guard count > 1 else { return region.size }
        let spread = Double(count - 1) * step(count: count, in: region, stagger: stagger,
                                              minimum: minimum)
        return Size(width: max(region.width - spread, minimumStagger),
                    height: max(region.height - spread, minimumStagger))
    }

    public static func frames(count: Int, in region: Rect,
                              stagger: Double = stagger,
                              minimum: Size = minimumSize) -> [Rect] {
        guard count > 0 else { return [] }
        guard count > 1 else { return [region] }
        let step = step(count: count, in: region, stagger: stagger, minimum: minimum)
        let size = size(count: count, in: region, stagger: stagger, minimum: minimum)
        return (0..<count).map { index in
            let offset = Double(index) * step
            return Rect(x: region.minX + offset, y: region.minY + offset,
                        width: size.width, height: size.height)
        }
    }
}
