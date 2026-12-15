import Foundation

public struct GuideTile: Equatable, Sendable {
    public let window: WindowId
    public let bundleId: String
    /// Panel-local, in guide points, with the separation inset already applied.
    public let rect: Rect

    public init(window: WindowId, bundleId: String, rect: Rect) {
        self.window = window
        self.bundleId = bundleId
        self.rect = rect
    }
}

public struct GuideColumn: Equatable, Sendable {
    public let id: ColumnId
    /// Panel-local and unseparated, so a separator lands on the boundary rather than an inset in from it.
    public let rect: Rect
    /// Top to bottom, each already separated.
    public let tiles: [GuideTile]
}

public struct GuideLayout: Equatable, Sendable {
    /// In global screen coordinates; everything else here is panel-local.
    public let panel: Rect
    public let columns: [GuideColumn]
    public let passing: [GuideTile]
    /// Sorted by window, so the layer pool rebuilds on the id set changing, never on dictionary order.
    public let tiles: [GuideTile]
    /// Degenerate by construction: a boundary is a line, so a column's has no width and a stack's no
    /// height.
    public let separators: [Rect]
    /// `nil` when focus is on nothing the strip places.
    public let ring: Rect?
    public let viewport: Rect

    public init(panel: Rect, columns: [GuideColumn], passing: [GuideTile] = [],
                ring: Rect? = nil, viewport: Rect, divides: Bool = true) {
        self.panel = panel
        self.columns = columns
        self.passing = passing
        self.tiles = (columns.flatMap(\.tiles) + passing).sorted { $0.window < $1.window }
        self.separators = divides ? GuideModel.boundaries(of: columns) : []
        self.ring = ring
        self.viewport = viewport
    }
}

/// In `Rect`'s top-left orientation: `topLeft` is the corner at `(minX, minY)`.
public struct Corners: Equatable, Sendable {
    public var topLeft: Double
    public var topRight: Double
    public var bottomRight: Double
    public var bottomLeft: Double

    public init(topLeft: Double, topRight: Double, bottomRight: Double, bottomLeft: Double) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    public static func uniform(_ radius: Double) -> Corners {
        Corners(topLeft: radius, topRight: radius, bottomRight: radius, bottomLeft: radius)
    }

    /// Concentric with these, on a rect inset by `d`.
    public func inset(by d: Double) -> Corners {
        Corners(topLeft: max(topLeft - d, 0), topRight: max(topRight - d, 0),
                bottomRight: max(bottomRight - d, 0), bottomLeft: max(bottomLeft - d, 0))
    }
}

public enum GuideModel {

    /// Guide points, applied after projection. With `column-gap` at its default of 0, the minimap would
    /// otherwise be one undifferentiated bar.
    static let separation = 1.5

    /// An empty workspace draws an empty ribbon: whether a guide goes up at all is the host's call.
    public static func layout(_ input: GuideInput, settings: PreviewGuideSettings) -> GuideLayout? {
        guard let projection = projection(settings: settings, working: input.workingArea,
                                          strip: input.strip) else { return nil }

        let columns = input.columns.compactMap { column -> GuideColumn? in
            let stack = column.windows.compactMap { window in
                input.frames[window.id].map { (window, projection.project($0)) }
            }
            guard !stack.isEmpty else { return nil }
            return GuideColumn(id: column.id,
                               rect: stack.reduce(Rect.zero) { $0.union($1.1) },
                               tiles: stack.map {
                                   GuideTile(window: $0.0.id, bundleId: $0.0.bundleId,
                                             rect: separated($0.1))
                               })
        }
        let passing = input.passing.compactMap { window in
            input.frames[window.id].map {
                GuideTile(window: window.id, bundleId: window.bundleId,
                          rect: separated(projection.project($0)))
            }
        }
        let ring = input.focus.flatMap { input.frames[$0] }
            .map { projection.project($0.displaced(by: input.focusDisplacement)) }

        return GuideLayout(panel: projection.panel, columns: columns, passing: passing,
                           ring: ring, viewport: projection.project(input.workingArea),
                           divides: input.divides)
    }

    /// Never more than a quarter of an extent, so a tile at a high `span` thins rather than inverting.
    static func separated(_ rect: Rect) -> Rect {
        rect.insetBy(dx: min(separation, rect.width / 4), dy: min(separation, rect.height / 4))
    }

    // Where the strip divides

    /// Midway across each gap, so a zero gap puts the line on the shared edge. Each spans all of what it
    /// divides, so the set reads as a grid rather than a row of ticks.
    static func boundaries(of columns: [GuideColumn]) -> [Rect] {
        var lines: [Rect] = []
        for column in columns {
            for (upper, lower) in zip(column.tiles, column.tiles.dropFirst()) {
                lines.append(Rect(x: column.rect.minX, y: (upper.rect.maxY + lower.rect.minY) / 2,
                                  width: column.rect.width, height: 0))
            }
        }
        for (left, right) in zip(columns, columns.dropFirst()) {
            let top = min(left.rect.minY, right.rect.minY)
            lines.append(Rect(x: (left.rect.maxX + right.rect.minX) / 2, y: top, width: 0,
                              height: max(left.rect.maxY, right.rect.maxY) - top))
        }
        return lines
    }

    /// A rect's own `radius`, except near a corner of `container`, where it takes the radius concentric
    /// with that corner (`outer − d`, `d` the larger of the two offsets) and gives it up continuously as
    /// it moves away. Capped at half the short side.
    public static func corners(of rect: Rect, in container: Rect, radius: Double,
                               outer: Double) -> Corners {
        // Clamped at zero: a tile hanging off the ribbon has its corner outside the clip, where the
        // ribbon's own curve is already what the eye sees.
        let left = max(rect.minX - container.minX, 0)
        let right = max(container.maxX - rect.maxX, 0)
        let top = max(rect.minY - container.minY, 0)
        let bottom = max(container.maxY - rect.maxY, 0)
        let cap = min(rect.width, rect.height) / 2
        func corner(_ a: Double, _ b: Double) -> Double {
            min(max(radius, outer - max(a, b)), cap)
        }
        return Corners(topLeft: corner(left, top), topRight: corner(right, top),
                       bottomRight: corner(right, bottom), bottomLeft: corner(left, bottom))
    }

    static let icon = (roomy: 0.6, crunched: 0.85, crunch: 0.5)

    /// A centred square padded by the tile's squareness: three fifths of the short side in a square
    /// tile, 85% at 2:1 or thinner, linear between. Fitted by aspect alone, a near-square tile's icon
    /// would fill it and read as a button.
    public static func placeholder(in size: Size) -> Rect {
        guard !size.isEmpty else { return .zero }
        let short = min(size.width, size.height)
        let squareness = short / max(size.width, size.height)
        let room = min(max((squareness - icon.crunch) / (1 - icon.crunch), 0), 1)
        let side = short * (icon.crunched + (icon.roomy - icon.crunched) * room)
        return Rect(x: (size.width - side) / 2, y: (size.height - side) / 2,
                    width: side, height: side)
    }

    /// The gap gives first: a panel with no room for it is clamped inside the area, not pushed off the
    /// display.
    public static func place(size: Size, within area: Rect, position: GuidePosition,
                             gap: Double) -> Rect {
        let free = area.inset(by: EdgeInsets(uniform: gap))
        let (fx, fy) = position.fractions
        let x = min(max(free.minX + max(free.width - size.width, 0) * fx, area.minX),
                    area.maxX - size.width)
        let y = min(max(free.minY + max(free.height - size.height, 0) * fy, area.minY),
                    area.maxY - size.height)
        return Rect(origin: Point(x: x, y: y), size: size)
    }

    public struct Projection: Equatable, Sendable {
        public let panel: Rect
        public let scale: Double
        /// The screen-space point the panel's top-left corner shows.
        public let origin: Point

        public func project(_ rect: Rect) -> Rect {
            Rect(x: (rect.minX - origin.x) * scale, y: (rect.minY - origin.y) * scale,
                 width: rect.width * scale, height: rect.height * scale)
        }
    }

    public static func projection(settings: PreviewGuideSettings, working: Rect,
                                  strip: Rect = .zero) -> Projection? {
        let k = settings.scale
        guard k > 0, !working.isEmpty else { return nil }

        let shown = shownWindow(settings: settings, working: working, strip: strip)
        let size = Size(width: k * shown.width, height: k * working.height)
        return Projection(panel: place(size: size, within: working, position: settings.position,
                                       gap: settings.gap),
                          scale: k, origin: Point(x: shown.minX, y: working.minY))
    }

    /// The strip's extent with the viewport, so the screen you're on always fits. Past `span` screens,
    /// it's `span` screens centred on the viewport and clamped inside the content, so at either end the
    /// marker travels instead.
    static func shownWindow(settings: PreviewGuideSettings, working: Rect, strip: Rect) -> (minX: Double,
                                                                                      width: Double) {
        let minX = strip.isEmpty ? working.minX : Swift.min(strip.minX, working.minX)
        let maxX = strip.isEmpty ? working.maxX : Swift.max(strip.maxX, working.maxX)
        let limit = settings.span * working.width
        guard maxX - minX > limit else { return (minX, maxX - minX) }
        // `min` after `max`, so a content range barely over the limit still lands inside it.
        let following = Swift.min(Swift.max(working.midX - limit / 2, minX), maxX - limit)
        return (following, limit)
    }
}
