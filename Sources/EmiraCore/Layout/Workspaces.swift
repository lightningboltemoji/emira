import Foundation

/// Not reachable as a value: `Workspaces` exposes each field as its own accessor, so no caller holds
/// a stale copy.
struct WorkspaceState: Sendable, Equatable, Codable {
    var layout: Layout

    /// Stale while this workspace is on screen, where `Motion.viewportOffset` is the authority; a
    /// switch writes it out and reads it back.
    var scrollOffset: Double

    /// Always a window on this strip (`Workspaces.reconcile` clears it otherwise), or a switch would
    /// focus nothing while the strip is full.
    var lastFocus: WindowId?

    init(layout: Layout = Layout(), scrollOffset: Double = 0, lastFocus: WindowId? = nil) {
        self.layout = layout
        self.scrollOffset = scrollOffset
        self.lastFocus = lastFocus
    }
}

/// Where a window in the Dock or behind ⌘H stood when it left.
public struct AwayPlace: Sendable, Equatable, Codable {
    public let window: WindowId
    public let workspace: WorkspaceName
    public let spot: Spot

    public init(window: WindowId, workspace: WorkspaceName, spot: Spot) {
        self.window = window
        self.workspace = workspace
        self.spot = spot
    }
}

public struct Workspaces: Sendable, Equatable, Codable {
    private var strips: [WorkspaceName: WorkspaceState]

    private var columnIds: ColumnAllocator

    public var defaultKind: Layout.Kind = .strip

    public private(set) var heightSelections: [WindowId: Int] = [:]

    public private(set) var heightOverrides: [WindowId: PresetSize] = [:]

    public private(set) var awayPlaces: [AwayPlace] = []

    public init(materializing name: WorkspaceName = .first, kind: Layout.Kind = .strip) {
        self.defaultKind = kind
        self.strips = [name: WorkspaceState(layout: Layout(kind: kind))]
        self.columnIds = ColumnAllocator()
    }

    /// Static, so a subscript setter can seed with it without overlapping its own access to `strips`.
    private static func fresh(_ kind: Layout.Kind) -> WorkspaceState {
        WorkspaceState(layout: Layout(kind: kind))
    }

    /// Never rebuild a live set with this: the allocator resumes past the highest id supplied, so it
    /// rewinds past a dropped column and can re-issue an id an animator is still keyed on.
    public init(showing name: WorkspaceName, strips: [WorkspaceName: Layout]) {
        self.strips = strips.mapValues { WorkspaceState(layout: $0) }
        self.strips[name] = self.strips[name] ?? WorkspaceState()
        let highest = strips.values.flatMap { $0.columns.map(\.id.raw) }.max() ?? 0
        self.columnIds = ColumnAllocator(next: highest + 1)
    }

    /// An address never materialized reads as an empty layout, so no caller branches on existence.
    public subscript(name: WorkspaceName) -> Layout {
        get { strips[name]?.layout ?? Layout(kind: defaultKind) }
        set { strips[name, default: Self.fresh(defaultKind)].layout = newValue }
    }

    public subscript(scrollOffsetOf name: WorkspaceName) -> Double {
        get { strips[name]?.scrollOffset ?? 0 }
        set { strips[name, default: Self.fresh(defaultKind)].scrollOffset = newValue }
    }

    public subscript(lastFocusOf name: WorkspaceName) -> WindowId? {
        get { strips[name]?.lastFocus }
        set { strips[name, default: Self.fresh(defaultKind)].lastFocus = newValue }
    }

    public mutating func materialize(_ name: WorkspaceName) {
        if strips[name] == nil { strips[name] = Self.fresh(defaultKind) }
    }

    /// Clamps rather than wraps: a relative ref with nowhere to go answers `here`.
    public func resolve(_ ref: WorkspaceRef, from here: WorkspaceName,
                        within reachable: [WorkspaceName]) -> WorkspaceName {
        switch ref {
        case .name(let name):     return name
        case .next:               return reachable.first { $0 > here } ?? here
        case .previous:           return reachable.last { $0 < here } ?? here
        case .nextOccupied:       return occupied(within: reachable).first { $0 > here } ?? here
        case .previousOccupied:   return occupied(within: reachable).last { $0 < here } ?? here
        }
    }

    public var occupied: [WorkspaceName] { materialized.filter { !self[$0].isEmpty } }

    private func occupied(within reachable: [WorkspaceName]) -> [WorkspaceName] {
        let allowed = Set(reachable)
        return occupied.filter(allowed.contains)
    }

    public var materialized: [WorkspaceName] { strips.keys.sorted() }

    /// Shown addresses first, so a visible strip owns the low park ordinals and its nubs never
    /// renumber as other workspaces fill.
    public func placementOrder(shown: [WorkspaceName]) -> [WorkspaceName] {
        shown + materialized.filter { !shown.contains($0) }
    }

    /// Membership, in name order: for a z-order, ask `windowIds(inPlacementOrder:)`.
    public var allWindowIds: [WindowId] {
        materialized.flatMap { self[$0].allWindowIds }
    }

    /// Back to front only where nothing overlaps, which a `stack` workspace's windows do.
    public func windowIds(inPlacementOrder shown: [WorkspaceName]) -> [WindowId] {
        placementOrder(shown: shown).flatMap { self[$0].allWindowIds }
    }

    public func workspace(of id: WindowId) -> WorkspaceName? {
        materialized.first { self[$0].columnIndex(ofWindow: id) != nil }
    }

    public func column(containing id: WindowId) -> (workspace: WorkspaceName, column: ColumnLayout)? {
        for name in materialized {
            let strip = self[name]
            if let i = strip.columnIndex(ofWindow: id) { return (name, strip.columns[i]) }
        }
        return nil
    }

    // Structural edits that mint columns, and so need the allocator. Every other edit is to one strip
    // and goes through `State.layout`.

    /// Departures leave every workspace, but newcomers join only `home`, beside `anchor`: synced
    /// layout by layout, each would adopt every window the others hold. A window in `away` is off
    /// every strip and coming back, so it rejoins where it stood rather than arriving new.
    public mutating func reconcile(tiledWindowIds ids: [WindowId], away: Set<WindowId> = [],
                                   onto home: WorkspaceName, insertingAfter anchor: WindowId? = nil) {
        materialize(home)
        let keep = Set(ids)
        // Read before the departures below remove them.
        for name in materialized {
            let strip = self[name]
            for id in strip.allWindowIds where away.contains(id) && !keep.contains(id) {
                guard let spot = strip.spot(of: id) else { continue }
                awayPlaces.append(AwayPlace(window: id, workspace: name,
                                            spot: remembering(spot, on: name)))
            }
        }
        var placed: Set<WindowId> = []
        for name in materialized {
            var strip = self[name]
            strip.removeWindows(notIn: keep)
            self[name] = strip
            placed.formUnion(strip.allWindowIds)
        }
        for id in ids where !placed.contains(id) {
            guard let place = awayPlaces.last(where: { $0.window == id }) else { continue }
            var strip = self[place.workspace]
            strip.rejoin(id, at: place.spot, columnIds: &columnIds)
            self[place.workspace] = strip
            placed.insert(id)
        }
        var strip = self[home]
        strip.adopt(ids.filter { !placed.contains($0) }, after: anchor, columnIds: &columnIds)
        self[home] = strip
        // A window that came back has read its place, and one that closed while away never will.
        awayPlaces.removeAll { !away.contains($0.window) }

        // Asked of the strip, not of `keep`, so a window still open on another address is forgotten too.
        for name in materialized {
            guard let remembered = strips[name]?.lastFocus,
                  self[name].columnIndex(ofWindow: remembered) == nil else { continue }
            strips[name]?.lastFocus = nil
        }

        // Asked of `keep`, not of the strips, so a window between two strips keeps its height, and of
        // `away`, so one coming back does.
        heightSelections = heightSelections.filter { keep.contains($0.key) || away.contains($0.key) }
        heightOverrides = heightOverrides.filter { keep.contains($0.key) || away.contains($0.key) }
    }

    /// `spot` with the windows already away from `name` put back into its order, so two that leave
    /// side by side come back in their order whichever returns first.
    private func remembering(_ spot: Spot, on name: WorkspaceName) -> Spot {
        var order = spot.order
        for place in awayPlaces where place.workspace == name && !order.contains(place.window) {
            let beside = place.spot.neighbour(of: place.window, where: order.contains)
            let at = beside.flatMap { n in order.firstIndex(of: n.window).map { n.after ? $0 + 1 : $0 } }
            order.insert(place.window, at: at ?? order.count)
        }
        return Spot(column: spot.column, row: spot.row, order: order)
    }

    /// Auto is a rung of the ladder (absent → 0 → … → last → absent), so one verb reaches every
    /// height and gets back.
    public mutating func cycleHeight(of window: WindowId, through cycle: PresetCycle) {
        heightOverrides[window] = nil
        guard cycle.count > 0, let current = heightSelections[window] else {
            heightSelections[window] = cycle.count > 0 ? 0 : nil
            return
        }
        let next = current + 1
        heightSelections[window] = next < cycle.count ? next : nil
    }

    /// Not bounds-checked: the bound depends on the column's height and its other windows, which this
    /// container doesn't know.
    public mutating func setHeightOverride(_ size: PresetSize, of window: WindowId) {
        heightOverrides[window] = size
    }

    public mutating func clearHeightIntent(of window: WindowId) {
        heightOverrides[window] = nil
        heightSelections[window] = nil
    }

    @discardableResult
    public mutating func extract(window: WindowId, toNewColumnAt index: Int) -> LayoutEdit {
        guard let name = workspace(of: window) else { return .none }
        var strip = self[name]
        let edit = strip.extract(window: window, toNewColumnAt: index, columnIds: &columnIds)
        self[name] = strip
        return edit
    }

    /// One call: a remove and an add would pass through a window on no strip, and a placement pass
    /// landing there would leave it wherever it was. Returns the edit to the source strip, the only
    /// one that can destroy a column.
    @discardableResult
    mutating func move(window: WindowId, to destination: WorkspaceName,
                       insertingAfter anchor: WindowId?) -> LayoutEdit {
        guard let source = workspace(of: window), source != destination else { return .none }

        var from = self[source]
        // Read before the removal, which may take the column with it.
        let intent = from.columnIndex(ofWindow: window).map { from.columns[$0] }
        let edit = from.remove(window: window)
        guard edit.moved else { return .none }
        self[source] = from
        if strips[source]?.lastFocus == window { strips[source]?.lastFocus = nil }

        var to = self[destination]
        to.adopt([window], after: anchor, like: intent, columnIds: &columnIds)
        self[destination] = to
        return edit
    }

    // Geometry across the whole set

    /// Park ordinals are one run across every strip, carried through each rather than counted here: a
    /// window with a park floor skips slots, so only the run knows how far a strip advanced it.
    public func targetFrames(_ placements: [StripPlacement]) -> [WindowId: Rect] {
        var cursor = 0
        return targetFrames(placements, parkingFrom: &cursor)
    }

    /// Leaves `cursor` past the strips' last slot, where a window on no strip continues the run.
    public func targetFrames(_ placements: [StripPlacement],
                             parkingFrom cursor: inout Int) -> [WindowId: Rect] {
        var frames: [WindowId: Rect] = [:]
        for placement in placements {
            let strip = self[placement.name]
        // Disjoint, since a window is on one strip, so the merge rule never runs.
            let theirs = placement.scrollOffset.map {
                strip.targetFrames(scrollOffset: $0, metrics: placement.metrics, parkingFrom: &cursor)
            } ?? strip.parkedFrames(metrics: placement.metrics, parkingFrom: &cursor)
            frames.merge(theirs) { existing, _ in existing }
        }
        return frames
    }

    /// Presentation only. A sign, not a distance, and the working area's height rather than the
    /// content area's, or a neighbour's edge would rest inside the outer gap.
    public func verticalOffset(of name: WorkspaceName, from shown: WorkspaceName,
                               metrics: LayoutMetrics) -> Double {
        guard name != shown else { return 0 }
        return name > shown ? metrics.workingArea.height : -metrics.workingArea.height
    }

    /// For one display's cover, so only the strips it holds. An off-screen strip takes its own stored
    /// offset, or a leaving strip would slide sideways; `widths` reaches every strip, so a resize
    /// keeps animating as it leaves.
    public func naturalFrames(shown: WorkspaceName, among owned: [WorkspaceName], scrollOffset: Double,
                              metrics: LayoutMetrics,
                              widths: [ColumnId: Double] = [:]) -> [WindowId: Rect] {
        var frames = self[shown].naturalFrames(scrollOffset: scrollOffset, metrics: metrics,
                                               widths: widths)
        for name in owned where name != shown {
            let dy = verticalOffset(of: name, from: shown, metrics: metrics)
            for (id, frame) in self[name].naturalFrames(scrollOffset: self[scrollOffsetOf: name],
                                                        metrics: metrics, widths: widths) {
                frames[id] = frame.offsetBy(dx: 0, dy: dy)
            }
        }
        return frames
    }

    /// Every strip, not only the shown one, or a parked window could never match its recorded answer
    /// and would be placed again on every event.
    public func uncorrectedSizes(_ placements: [StripPlacement]) -> [WindowId: Size] {
        var sizes: [WindowId: Size] = [:]
        for placement in placements {
            for (id, frame) in self[placement.name].naturalFrames(scrollOffset: 0,
                                                                  metrics: placement.metrics.uncorrected) {
                sizes[id] = frame.size
            }
        }
        return sizes
    }
}

/// A `nil` `scrollOffset` parks the strip in full. Carries what `Monitors` and `Motion` know, so
/// `Workspaces` needn't know they exist.
public struct StripPlacement: Sendable, Equatable {
    public let name: WorkspaceName
    public let metrics: LayoutMetrics
    public let scrollOffset: Double?

    public init(name: WorkspaceName, metrics: LayoutMetrics, scrollOffset: Double?) {
        self.name = name
        self.metrics = metrics
        self.scrollOffset = scrollOffset
    }
}
