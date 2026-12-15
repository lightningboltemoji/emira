import Foundation

// Strip columns are laid out in strip space (x from 0) and pulled into the viewport as
// `contentArea.minX + (stripX − scrollOffset)`; parked frames are already in screen space.

/// What the fullscreen toggle undoes. Each half applies only if its column is still on the strip.
public struct Fullscreen: Sendable, Equatable, Codable {
    /// Where the window was expelled from; absent if it was already alone in its column.
    public struct Stack: Sendable, Equatable, Codable {
        public let column: ColumnId
        public let row: Int

        public init(column: ColumnId, row: Int) {
            self.column = column
            self.row = row
        }
    }

    /// A column and its distance from the content area's left edge rather than an offset, which a
    /// change left of the column would break.
    public struct Anchor: Sendable, Equatable, Codable {
        public let column: ColumnId
        public let dx: Double

        public init(column: ColumnId, dx: Double) {
            self.column = column
            self.dx = dx
        }
    }

    /// `asked` is the `fullscreen` verb and outlives a neighbour arriving; `solo` is
    /// `fullscreen-when-alone` and lifts when the window has company.
    public enum Origin: Sendable, Equatable, Codable {
        case asked
        case solo
    }

    public var stack: Stack?
    public var anchor: Anchor?
    public var origin: Origin

    public init(stack: Stack? = nil, anchor: Anchor? = nil, origin: Origin = .asked) {
        self.stack = stack
        self.anchor = anchor
        self.origin = origin
    }

    /// Nothing to undo: for a window carrying the full width somewhere its old arrangement isn't.
    public static let plain = Fullscreen()

    static func plain(_ origin: Origin) -> Fullscreen { Fullscreen(origin: origin) }
}

public struct ColumnLayout: Sendable, Equatable, Codable {
    public let id: ColumnId
    /// Top to bottom; never empty.
    public var windowIds: [WindowId]
    public var widthPreset: Int
    public var widthOverride: PresetSize?
    /// Not exclusive: two fullscreen columns are two full-width columns, each undoing on its own.
    public var fullscreen: Fullscreen?

    public var isFullscreen: Bool { fullscreen != nil }

    public init(id: ColumnId, windowIds: [WindowId], widthPreset: Int = 0,
                widthOverride: PresetSize? = nil, fullscreen: Fullscreen? = nil) {
        self.id = id
        self.windowIds = windowIds
        self.widthPreset = widthPreset
        self.widthOverride = widthOverride
        self.fullscreen = fullscreen
    }

    /// A fullscreen `source` lends its width, not its undo record, whose columns may be gone.
    init(id: ColumnId, window: WindowId, like source: ColumnLayout?) {
        self.init(id: id, windowIds: [window], widthPreset: source?.widthPreset ?? 0,
                  widthOverride: source?.widthOverride,
                  fullscreen: source?.fullscreen.map { .plain($0.origin) })
    }
}

public struct Spot: Sendable, Equatable, Codable {
    public let column: ColumnLayout
    public let row: Int
    public let order: [WindowId]

    public init(column: ColumnLayout, row: Int, order: [WindowId]) {
        self.column = column
        self.row = row
        self.order = order
    }

    func neighbour(of window: WindowId,
                   where isHere: (WindowId) -> Bool) -> (window: WindowId, after: Bool)? {
        guard let i = order.firstIndex(of: window) else { return nil }
        if let left = order[..<i].last(where: isHere) { return (left, true) }
        if let right = order[(i + 1)...].first(where: isHere) { return (right, false) }
        return nil
    }
}

/// The width intent rather than points, so only `LayoutMetrics.pinWidth` resolves and clamps it.
public struct PinBand: Sendable, Equatable {
    public let window: WindowId
    public let widthPreset: Int
    public let widthOverride: PresetSize?

    public init(window: WindowId, widthPreset: Int = 0, widthOverride: PresetSize? = nil) {
        self.window = window
        self.widthPreset = widthPreset
        self.widthOverride = widthOverride
    }
}

/// The box. What the window covers on the glass is rounded by its corner, which only the capture
/// side can measure.
public struct PinnedFrame: Sendable, Equatable, Codable {
    public let window: WindowId
    public let frame: Rect

    public init(window: WindowId, frame: Rect) {
        self.window = window
        self.frame = frame
    }
}

/// A display's and the config's inputs to a `Layout`, passed per call and never stored.
public struct LayoutMetrics: Sendable, Equatable {
    /// Already inset past the menu bar and Dock by the shell.
    public var workingArea: Rect
    public var widthPresets: PresetCycle
    public var heightPresets: PresetCycle
    public var heightSelections: [WindowId: Int]
    public var heightOverrides: [WindowId: PresetSize]
    public var columnGap: Double
    public var windowGap: Double
    /// Not folded into `Config.struts`: the cover clips to the strut-inset region, and an outer gap
    /// is crossed in motion.
    public var outerGaps: EdgeInsets
    public var corrections: [WindowId: SizeCorrection]
    public var parkFloors: [WindowId: Double]
    /// The desktop's lot, not this display's.
    public var parkingLot: ParkingLot
    /// This display's alone, unlike the lot: a pin belongs to a screen.
    public var pins: [PinSide: PinBand]
    public var neighbourhood: Neighbourhood
    public var fullScreen: Set<WindowId>

    public init(
        workingArea: Rect,
        widthPresets: PresetCycle = .defaultWidths,
        heightPresets: PresetCycle = .defaultHeights,
        heightSelections: [WindowId: Int] = [:],
        heightOverrides: [WindowId: PresetSize] = [:],
        columnGap: Double = 0,
        windowGap: Double = 0,
        outerGaps: EdgeInsets = .zero,
        corrections: [WindowId: SizeCorrection] = [:],
        parkFloors: [WindowId: Double] = [:],
        parkingLot: ParkingLot? = nil,
        pins: [PinSide: PinBand] = [:],
        neighbourhood: Neighbourhood? = nil,
        fullScreen: Set<WindowId> = []
    ) {
        self.workingArea = workingArea
        self.widthPresets = widthPresets
        self.heightPresets = heightPresets
        self.heightSelections = heightSelections
        self.heightOverrides = heightOverrides
        self.columnGap = columnGap
        self.windowGap = windowGap
        self.outerGaps = outerGaps
        self.corrections = corrections
        self.parkFloors = parkFloors
        self.parkingLot = parkingLot ?? ParkingLot(frame: workingArea)
        self.pins = pins
        self.neighbourhood = neighbourhood ?? Neighbourhood(frame: workingArea)
        self.fullScreen = fullScreen
    }

    /// Nominal: what a proportion is a share of.
    public var nominalArea: Rect { workingArea.inset(by: outerGaps) }

    /// Logical: where the strip lives.
    public var contentArea: Rect { nominalArea.inset(by: logicalPinInsets) }

    /// Physical: what's on screen.
    public var screenArea: Rect { workingArea.inset(by: physicalPinInsets) }

    public var widthExtent: Extent { Extent(span: nominalArea.width, gap: columnGap) }

    /// The overflow the pins caused comes off; overflow the intent asked for (`[1.5]`) stays.
    public func squeezed(_ width: Double) -> Double {
        Swift.min(width, contentArea.width) + Swift.max(width - nominalArea.width, 0)
    }

    /// The inverse of `squeezed`, for a writer storing a width measured on screen. Every width from
    /// the clear width to the screen's squeezes to the clear width, so landing there keeps `current`
    /// if it's one of them.
    public func unsqueezed(_ width: Double, keeping current: Double) -> Double {
        let clear = contentArea.width, full = nominalArea.width, slack = Tolerance.placement
        guard abs(width - clear) > slack else {
            return current >= clear - slack && current <= full + slack ? current : width
        }
        return width < clear ? width : width + full - clear
    }

    public var heightExtent: Extent { Extent(span: contentArea.height, gap: windowGap) }

    /// `widenedBy` is a sweep's travel, so the swept query composes with this one: if they disagreed,
    /// so would the capture scope and the park set.
    public func physicalViewport(at offset: Double, widenedBy extra: Double = 0)
        -> (width: Double, offset: Double) {
        (screenArea.width + extra, offset - (contentArea.minX - screenArea.minX))
    }

    /// A backstop for apps that accept any size; the real bound is what the app answers.
    public static let minimumColumnWidth: Double = 100

    /// A share of the screen, not of what the other pin left, so two pins aren't a fixed point;
    /// clamped so the strip keeps a column's worth.
    public func pinWidth(_ side: PinSide) -> Double? {
        guard let band = pins[side] else { return nil }
        let held = Double(pins.count)
        let ceiling = (nominalArea.width - Self.minimumColumnWidth - held * columnGap) / held
        let intent = band.widthOverride ?? widthPresets.size(at: band.widthPreset)
        return Swift.max(Swift.min(widthExtent.resolve(intent), ceiling), 0)
    }

    private var logicalPinInsets: EdgeInsets {
        EdgeInsets(left: pinWidth(.left).map { $0 + columnGap } ?? 0,
                   right: pinWidth(.right).map { $0 + columnGap } ?? 0)
    }

    private var physicalPinInsets: EdgeInsets {
        EdgeInsets(left: pinWidth(.left).map { outerGaps.left + $0 } ?? 0,
                   right: pinWidth(.right).map { outerGaps.right + $0 } ?? 0)
    }

    public func pinFrame(_ side: PinSide) -> Rect? {
        guard let width = pinWidth(side) else { return nil }
        let area = nominalArea
        return Rect(x: side == .left ? area.minX : area.maxX - width, y: area.minY,
                    width: width, height: area.height)
    }

    public var pinFrames: [PinnedFrame] {
        PinSide.allCases.compactMap { side in
            guard let band = pins[side], let frame = pinFrame(side) else { return nil }
            return PinnedFrame(window: band.window, frame: frame)
        }
    }

    /// The only place the height stack resolves, so no caller reads one rung without the other.
    public func heightIntent(of id: WindowId) -> WindowHeight {
        if let override = heightOverrides[id] { return .preset(override) }
        if let selection = heightSelections[id] { return .preset(heightPresets.size(at: selection)) }
        return .auto
    }

    /// The question a correction answers is the same code with no answers, so the two can't drift.
    public var uncorrected: LayoutMetrics {
        var copy = self
        copy.corrections = [:]
        return copy
    }
}

public struct LayoutEdit: Sendable, Equatable {
    /// `false`: nothing was touched, not even the allocator.
    public let moved: Bool
    /// The column this edit emptied and removed. `Motion` may still hold an animator keyed by it,
    /// and nothing else will mention it again.
    public let destroyedColumn: ColumnId?

    public init(moved: Bool, destroyedColumn: ColumnId?) {
        self.moved = moved
        self.destroyedColumn = destroyedColumn
    }

    public static let none = LayoutEdit(moved: false, destroyedColumn: nil)
}

/// A parameter to `Layout`'s minting mutators rather than a field: per-strip allocators would mint
/// the same id on two workspaces, and `Motion.columnWidths` is keyed by a bare `ColumnId`.
public struct ColumnAllocator: Sendable, Equatable, Codable {
    private var next: UInt64

    public init() {
        self.next = 1
    }

    public init(next: UInt64) {
        self.next = Swift.max(next, 1)
    }

    public mutating func mint() -> ColumnId {
        defer { next += 1 }
        return ColumnId(next)
    }

    // Encode as the bare number, as `Id` does — a legible dump.
    public init(from decoder: any Decoder) throws {
        next = try decoder.singleValueContainer().decode(UInt64.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(next)
    }
}

/// Mints nothing of its own, so its `Equatable` is purely structural.
public struct Layout: Sendable, Equatable, Codable {

    /// Stored here, not in `LayoutMetrics`: metrics are a display's, and a parked workspace would
    /// take the shown one's kind.
    public enum Kind: String, Sendable, Equatable, Codable, CaseIterable {
        case strip
        case stack
    }

    /// Every column non-empty and each window in at most one, kept by the mutators below.
    public private(set) var columns: [ColumnLayout]

    public private(set) var kind: Kind

    /// Lifts a `solo` fullscreen, which on a cascade would be a shadow nothing takes back off.
    public mutating func setKind(_ kind: Kind) {
        guard kind != self.kind else { return }
        self.kind = kind
        for i in columns.indices where columns[i].fullscreen?.origin == .solo {
            columns[i].fullscreen = nil
        }
    }

    public init(kind: Kind = .strip) {
        self.columns = []
        self.kind = kind
    }

    /// Ids are taken as given; keeping the allocator past them is the caller's job.
    public init(columns: [ColumnLayout], kind: Kind = .strip) {
        self.columns = columns
        self.kind = kind
    }

    public var isEmpty: Bool { columns.isEmpty }

    public func columnIndex(ofWindow id: WindowId) -> Int? {
        columns.firstIndex { $0.windowIds.contains(id) }
    }

    public func columnIndex(withId id: ColumnId) -> Int? {
        columns.firstIndex { $0.id == id }
    }

    /// Left to right, top to bottom, and under `stack` from the back slot forward. Not a z-order.
    public var allWindowIds: [WindowId] {
        columns.flatMap(\.windowIds)
    }

    /// Surviving columns keep their ids and order. `anchor` must be the window focused before the
    /// newcomer arrived: the newcomer, focused by now, has no column to sit beside.
    public mutating func reconcile(tiledWindowIds ids: [WindowId],
                                   insertingAfter anchor: WindowId? = nil,
                                   columnIds: inout ColumnAllocator) {
        removeWindows(notIn: Set(ids))
        let present = Set(allWindowIds)
        adopt(ids.filter { !present.contains($0) }, after: anchor, columnIds: &columnIds)
    }

    public mutating func removeWindows(notIn keep: Set<WindowId>) {
        for i in columns.indices {
            columns[i].windowIds.removeAll { !keep.contains($0) }
        }
        columns.removeAll { $0.windowIds.isEmpty }
    }

    /// The caller guarantees each newcomer is on no strip. `source` lends its width intent, for a
    /// window already on screen at that width.
    public mutating func adopt(_ newcomers: [WindowId], after anchor: WindowId?,
                               like source: ColumnLayout? = nil,
                               columnIds: inout ColumnAllocator) {
        guard !newcomers.isEmpty else { return }
        var at = anchor.flatMap { columnIndex(ofWindow: $0) }.map { $0 + 1 } ?? columns.count
        for id in newcomers {
            columns.insert(ColumnLayout(id: columnIds.mint(), window: id, like: source), at: at)
            at += 1
        }
    }

    public func spot(of window: WindowId) -> Spot? {
        guard let i = columnIndex(ofWindow: window),
              let row = columns[i].windowIds.firstIndex(of: window) else { return nil }
        return Spot(column: columns[i], row: row, order: allWindowIds)
    }

    /// As with `adopt`, `window` must be on no strip.
    public mutating func rejoin(_ window: WindowId, at spot: Spot, columnIds: inout ColumnAllocator) {
        if let i = columnIndex(withId: spot.column.id) {
            columns[i].windowIds.insert(window, at: Swift.min(spot.row, columns[i].windowIds.count))
            return
        }
        let at = spot.neighbour(of: window, where: { columnIndex(ofWindow: $0) != nil })
            .flatMap { n in columnIndex(ofWindow: n.window).map { n.after ? $0 + 1 : $0 } }
            ?? columns.count
        columns.insert(ColumnLayout(id: columnIds.mint(), window: window, like: spot.column), at: at)
    }

    /// Internal: it leaves a window on no strip, so only `Workspaces.move(window:to:insertingAfter:)`,
    /// which puts it down again, may call it.
    @discardableResult
    mutating func remove(window: WindowId) -> LayoutEdit {
        guard let from = columnIndex(ofWindow: window) else { return .none }
        columns[from].windowIds.removeAll { $0 == window }
        guard columns[from].windowIds.isEmpty else {
            return LayoutEdit(moved: true, destroyedColumn: nil)
        }
        let destroyed = columns[from].id
        columns.remove(at: from)
        return LayoutEdit(moved: true, destroyedColumn: destroyed)
    }

    /// Clears the shadows above it, so a cycle resumes the ladder where it was left rather than
    /// guessing the rung nearest a grown width.
    public mutating func setWidthPreset(_ index: Int, ofColumn id: ColumnId) {
        guard let i = columnIndex(withId: id) else { return }
        columns[i].widthPreset = index
        columns[i].widthOverride = nil
        columns[i].fullscreen = nil
    }

    /// Not bounds-checked: the bound depends on the working area and the direction asked, which the
    /// reducer knows.
    public mutating func setWidthOverride(_ size: PresetSize, ofColumn id: ColumnId) {
        guard let i = columnIndex(withId: id) else { return }
        columns[i].widthOverride = size
        columns[i].fullscreen = nil
    }

    public mutating func setFullscreen(_ record: Fullscreen?, ofColumn id: ColumnId) {
        guard let i = columnIndex(withId: id) else { return }
        columns[i].fullscreen = record
    }

    /// `strip` only: a lone tile on a cascade already fills the region.
    mutating func applySoloFullscreen(_ enabled: Bool) {
        guard kind == .strip else { return }
        let solo = enabled && columns.count == 1 && columns[0].windowIds.count == 1
        for i in columns.indices {
            if solo && columns[i].fullscreen == nil {
                columns[i].fullscreen = .plain(.solo)
            } else if !solo && columns[i].fullscreen?.origin == .solo {
                columns[i].fullscreen = nil
            }
        }
    }

    // Editing primitives
    //
    // Total: an unknown id is a no-op and indices clamp, which is where no wrapping at the edge comes
    // from. One call each, since remove-then-insert would pass through an empty column.

    /// `index` is the column's position in the resulting array.
    @discardableResult
    public mutating func moveColumn(_ id: ColumnId, to index: Int) -> LayoutEdit {
        guard let from = columnIndex(withId: id) else { return .none }
        let to = Swift.min(Swift.max(index, 0), columns.count - 1)
        guard to != from else { return .none }
        let column = columns.remove(at: from)
        columns.insert(column, at: to)
        return LayoutEdit(moved: true, destroyedColumn: nil)
    }

    @discardableResult
    public mutating func moveWindowWithinColumn(_ window: WindowId, to row: Int) -> LayoutEdit {
        guard let i = columnIndex(ofWindow: window),
              let from = columns[i].windowIds.firstIndex(of: window) else { return .none }
        let to = Swift.min(Swift.max(row, 0), columns[i].windowIds.count - 1)
        guard to != from else { return .none }
        columns[i].windowIds.remove(at: from)
        columns[i].windowIds.insert(window, at: to)
        return LayoutEdit(moved: true, destroyedColumn: nil)
    }

    @discardableResult
    public mutating func move(window: WindowId, toColumn target: ColumnId, at row: Int) -> LayoutEdit {
        guard let from = columnIndex(ofWindow: window),
              let to = columnIndex(withId: target),
              to != from else { return .none }
        let insertion = Swift.min(Swift.max(row, 0), columns[to].windowIds.count)
        // Insert first, since removing an emptied source shifts `to`; safe only because `to != from`.
        columns[to].windowIds.insert(window, at: insertion)
        columns[from].windowIds.removeAll { $0 == window }
        guard columns[from].windowIds.isEmpty else {
            return LayoutEdit(moved: true, destroyedColumn: nil)
        }
        let destroyed = columns[from].id
        columns.remove(at: from)
        return LayoutEdit(moved: true, destroyedColumn: destroyed)
    }

    /// The new column inherits the source's width intent, or an expel would snap a grown or
    /// fullscreen column back to its rung. A window already alone is a no-op rather than a rebuild,
    /// which would change the `ColumnId` animation is keyed on.
    @discardableResult
    public mutating func extract(window: WindowId, toNewColumnAt index: Int,
                                 columnIds: inout ColumnAllocator) -> LayoutEdit {
        // The guard precedes the mint on purpose: a no-op must not consume an id.
        guard let from = columnIndex(ofWindow: window),
              columns[from].windowIds.count > 1 else { return .none }
        let source = columns[from]
        let to = Swift.min(Swift.max(index, 0), columns.count)
        columns[from].windowIds.removeAll { $0 == window }
        columns.insert(ColumnLayout(id: columnIds.mint(), windowIds: [window],
                                    widthPreset: source.widthPreset,
                                    widthOverride: source.widthOverride,
                                    fullscreen: source.fullscreen.map { .plain($0.origin) }),
                       at: to)
        return LayoutEdit(moved: true, destroyedColumn: nil)
    }

    /// Meaningless under `stack`. `widths` holds in-flight widths in points, for the presentation
    /// plane; every other question is where the strip is going.
    public func strip(metrics: LayoutMetrics, widths: [ColumnId: Double] = [:]) -> Strip {
        let resolved = columns.map { column in
            widths[column.id] ?? resolvedWidth(of: column, metrics: metrics)
        }
        return Strip(columnWidths: resolved, gap: metrics.columnGap)
    }

    /// A column is as wide as the widest its windows can achieve for the width it asked: an answered
    /// window gives its answer, an unasked one the intent. One `max` covers both directions. Once an
    /// answer is in play it's capped at the clear width, so two stacked windows on different grids
    /// can't chase each other upward.
    public func resolvedWidth(of column: ColumnLayout, metrics: LayoutMetrics) -> Double {
        let intent = uncorrectedWidth(of: column, metrics: metrics)
        var answered = false
        let achievable = column.windowIds.map { id -> Double in
            guard let answer = metrics.corrections[id]?.width(forQuestion: intent) else { return intent }
            answered = true
            return answer
        }
        // With no answer the intent stands uncapped, so `width-presets = [1.5]` is honoured.
        guard answered, let widest = achievable.max() else { return intent }
        return Swift.min(widest, metrics.contentArea.width)
    }

    /// What a correction answers. An answer matched to a question nobody asked is the one way this
    /// machinery goes wrong.
    private func uncorrectedWidth(of column: ColumnLayout, metrics: LayoutMetrics) -> Double {
        metrics.squeezed(nominalWidth(of: column, metrics: metrics))
    }

    public func nominalWidth(of column: ColumnLayout, metrics: LayoutMetrics) -> Double {
        metrics.widthExtent.resolve(column.isFullscreen ? .proportion(1.0)
            : column.widthOverride ?? metrics.widthPresets.size(at: column.widthPreset))
    }

    public func resolvedWidth(ofColumn id: ColumnId, metrics: LayoutMetrics) -> Double? {
        columnIndex(withId: id).map { resolvedWidth(of: columns[$0], metrics: metrics) }
    }

    public func uncorrectedSize(of window: WindowId, metrics: LayoutMetrics) -> Size? {
        naturalFrames(scrollOffset: 0, metrics: metrics.uncorrected)[window]?.size
    }

    private func columnStripFrames(_ s: Strip, area: Rect, metrics: LayoutMetrics) -> [[Rect]] {
        columns.enumerated().map { (i, column) in
            let box = Rect(x: s.leftEdge(of: i), y: area.minY,
                           width: s.columnWidths[i], height: area.height)
            let intents = column.windowIds.map(metrics.heightIntent(of:))
            // The question each window's correction is keyed on: the height actually offered, with
            // nobody answering back.
            let share = Column(frame: box, windowHeights: intents,
                               gap: metrics.windowGap).resolvedHeights()
            return Column(
                frame: box,
                windowHeights: intents,
                gap: metrics.windowGap,
                heightBounds: zip(column.windowIds, share).map { id, question in
                    metrics.corrections[id]?.heightBound(forQuestion: question)
                }
            ).windowFrames()
        }
    }

    /// A parked window keeps its tiled size. `cursor` is the park run across every strip, carried in
    /// and out.
    public func targetFrames(scrollOffset: Double, metrics: LayoutMetrics,
                             parkingFrom cursor: inout Int) -> [WindowId: Rect] {
        let natural = naturalFrames(scrollOffset: scrollOffset, metrics: metrics)
        let placed = Set(placedWindowIds(scrollOffset: scrollOffset, metrics: metrics))
        let lot = metrics.parkingLot

        var frames: [WindowId: Rect] = [:]
        // Layout order, so the run is reproducible; whole points, since AX stores nothing finer.
        for id in allWindowIds where !metrics.fullScreen.contains(id) {
            guard let frame = natural[id] else { continue }
            frames[id] = (placed.contains(id) ? frame
                : Self.park(id, size: frame.size, in: lot, at: &cursor, metrics: metrics)).rounded()
        }
        return frames
    }

    public func placedWindowIds(scrollOffset: Double, metrics: LayoutMetrics) -> [WindowId] {
        let peeking = peekingFrames(scrollOffset: scrollOffset, metrics: metrics)
        return visibleWindowIds(scrollOffset: scrollOffset, metrics: metrics).filter { peeking[$0] == nil }
    }

    public func peekingFrames(scrollOffset: Double, metrics: LayoutMetrics) -> [WindowId: Rect] {
        guard kind == .strip, !metrics.neighbourhood.others.isEmpty else { return [:] }
        let natural = naturalFrames(scrollOffset: scrollOffset, metrics: metrics)
        var frames: [WindowId: Rect] = [:]
        for id in visibleWindowIds(scrollOffset: scrollOffset, metrics: metrics) {
            guard let frame = natural[id]?.rounded(), !metrics.neighbourhood.draws(frame) else { continue }
            frames[id] = frame
        }
        return frames
    }

    public func targetFrames(scrollOffset: Double, metrics: LayoutMetrics) -> [WindowId: Rect] {
        var cursor = 0
        return targetFrames(scrollOffset: scrollOffset, metrics: metrics, parkingFrom: &cursor)
    }

    public func parkedFrames(metrics: LayoutMetrics, parkingFrom cursor: inout Int) -> [WindowId: Rect] {
        // Any offset: no kind's sizes depend on the scroll.
        let natural = naturalFrames(scrollOffset: 0, metrics: metrics)
        let lot = metrics.parkingLot

        var frames: [WindowId: Rect] = [:]
        for id in allWindowIds where !metrics.fullScreen.contains(id) {
            guard let frame = natural[id] else { continue }
            frames[id] = Self.park(id, size: frame.size, in: lot, at: &cursor, metrics: metrics).rounded()
        }
        return frames
    }

    private static func park(_ id: WindowId, size: Size, in lot: ParkingLot,
                             at cursor: inout Int, metrics: LayoutMetrics) -> Rect {
        let ordinal = lot.ordinal(atLeast: cursor, clearing: metrics.parkFloors[id] ?? 0)
        cursor = ordinal + 1
        return lot.slot(ordinal: ordinal, size: size)
    }

    /// `targetFrames` without parking, for the presentation plane: an off-screen column slides off
    /// the edge rather than jumping to its nub. Passing `widths` here and nowhere else is the whole of
    /// the resize animation.
    public func naturalFrames(scrollOffset: Double, metrics: LayoutMetrics,
                              widths: [ColumnId: Double] = [:]) -> [WindowId: Rect] {
        switch kind {
        case .strip: return stripFrames(scrollOffset: scrollOffset, metrics: metrics, widths: widths)
        case .stack: return stackFrames(metrics: metrics)
        }
    }

    private func stripFrames(scrollOffset: Double, metrics: LayoutMetrics,
                             widths: [ColumnId: Double]) -> [WindowId: Rect] {
        let area = metrics.contentArea
        let s = strip(metrics: metrics, widths: widths)
        let dx = area.minX - scrollOffset
        let stripFrames = columnStripFrames(s, area: area, metrics: metrics)

        var frames: [WindowId: Rect] = [:]
        for (i, column) in columns.enumerated() {
            for (w, f) in zip(column.windowIds, stripFrames[i]) {
                frames[w] = f.offsetBy(dx: dx, dy: 0)
            }
        }
        return frames
    }

    private func stackFrames(metrics: LayoutMetrics) -> [WindowId: Rect] {
        let region = metrics.contentArea
        let ids = allWindowIds
        var frames = Dictionary(uniqueKeysWithValues:
            zip(ids, Stack.frames(count: ids.count, in: region)))
        for column in columns where column.isFullscreen {
            for id in column.windowIds { frames[id] = region }
        }
        return frames
    }

    public func visibleWindowIds(scrollOffset: Double, metrics: LayoutMetrics) -> [WindowId] {
        guard kind == .strip else { return allWindowIds.filter { !metrics.fullScreen.contains($0) } }
        let view = metrics.physicalViewport(at: scrollOffset)
        return windowIds(inColumns: strip(metrics: metrics)
            .visibleColumnIndices(viewportWidth: view.width, offset: view.offset), metrics: metrics)
    }

    /// Swept rather than start ∪ end, or columns between the two cross the screen with no layer. The
    /// shoulders aren't `visibleWindowIds`' business: the reducer parks its complement.
    public func sweptWindowIds(from: Double, to: Double, metrics: LayoutMetrics) -> [WindowId] {
        guard kind == .strip else { return allWindowIds.filter { !metrics.fullScreen.contains($0) } }
        let strip = strip(metrics: metrics)
        // The same physical viewport as `visibleWindowIds`: a scope narrower than the placed set is a
        // window on screen with no layer.
        let view = metrics.physicalViewport(at: Swift.min(from, to), widenedBy: abs(to - from))
        let swept = strip.visibleColumnIndices(viewportWidth: view.width, offset: view.offset)
        return windowIds(inColumns: strip.shoulderedColumnIndices(swept), metrics: metrics)
    }

    private func windowIds(inColumns indices: [Int], metrics: LayoutMetrics) -> [WindowId] {
        let wanted = Set(indices)
        return columns.enumerated()
            .filter { wanted.contains($0.offset) }
            .flatMap { $0.element.windowIds }
            .filter { !metrics.fullScreen.contains($0) }
    }

    // Scroll targets
    //
    // Against the logical viewport, unlike visibility: revealing a column puts it inside the margin.
    // Under `stack` each is 0, which is how a cascade's scrolling goes inert without a branch.

    public func scrollOffsetToReveal(window id: WindowId, from offset: Double, metrics: LayoutMetrics) -> Double? {
        guard let i = columnIndex(ofWindow: id) else { return nil }
        guard kind == .strip else { return 0 }
        return strip(metrics: metrics).offsetToReveal(i, viewportWidth: metrics.contentArea.width, from: offset)
    }

    /// Not applied to `scrollOffsetToCenter`, which at the ends means showing space past the strip.
    public func clampScrollOffset(_ offset: Double, metrics: LayoutMetrics) -> Double {
        guard kind == .strip else { return 0 }
        return strip(metrics: metrics).clampOffset(offset, viewportWidth: metrics.contentArea.width)
    }

    /// `centered` rests on column centres, or a magnet would fight the next focus command.
    public func magnetScrollOffset(nearest offset: Double, metrics: LayoutMetrics,
                                   centered: Bool) -> Double {
        guard kind == .strip else { return 0 }
        return strip(metrics: metrics).magnetOffset(nearest: offset,
                                                    viewportWidth: metrics.contentArea.width,
                                                    centered: centered)
    }

    public func scrollOffsetToCenter(window id: WindowId, metrics: LayoutMetrics) -> Double? {
        guard let i = columnIndex(ofWindow: id) else { return nil }
        guard kind == .strip else { return 0 }
        return strip(metrics: metrics).offsetToCenter(i, viewportWidth: metrics.contentArea.width)
    }

    /// One expression, so where a column would rest and whether it's there already can't disagree,
    /// nor the settings preview and the reducer.
    public func scrollOffsetToFrame(window id: WindowId, from offset: Double,
                                    metrics: LayoutMetrics, center: Bool) -> Double? {
        center ? scrollOffsetToCenter(window: id, metrics: metrics)
               : scrollOffsetToReveal(window: id, from: offset, metrics: metrics)
    }

    public func resizeDetent(ofColumn id: ColumnId, growing: Bool, metrics: LayoutMetrics,
                             offset: Double, centered: Bool) -> Double? {
        guard kind == .strip, let index = columnIndex(withId: id) else { return nil }
        return strip(metrics: metrics).resizeDetent(ofColumn: index, growing: growing,
                                                    viewportWidth: metrics.contentArea.width,
                                                    offset: offset, centered: centered)
    }
}
