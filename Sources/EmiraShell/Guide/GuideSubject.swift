import Foundation
import EmiraCore

// Here rather than beside `GuideInput` in `EmiraCore` because the guide model must not need a `State`:
// the settings window builds its input from a mock desktop.

extension GuideInput {

    /// `nil` with nothing to project onto: no display known yet, or this one gone.
    public init?(state: State, monitor: MonitorId) {
        guard let metrics = state.metrics(of: monitor),
              let shown = state.monitors.shown(on: monitor) else { return nil }

        // This display's own workspaces: the neighbours that slide through the panel during a switch.
        let owned = state.monitors.owned(of: monitor)
        var frames = state.workspaces.naturalFrames(shown: shown, among: owned,
                                                    scrollOffset: state.motion.offset(of: monitor).current,
                                                    metrics: metrics,
                                                    widths: state.motion.currentColumnWidths)
        // No strip places a pin, so pins land in `passing` below: a tile that divides nothing.
        for pin in metrics.pinFrames { frames[pin.window] = pin.frame }
        // The shown strip sizes the guide; during a switch that's already the one being switched to.
        let drawn = state.workspaces[shown]
        var columns = drawn.columns.map { column in
            GuideInput.Column(id: column.id,
                              windows: column.windowIds.compactMap { GuideInput.Window(state, $0) })
        }
        // A cascade's tiles overlap, so they're drawn in the desktop's order, keyed on each singleton
        // column's window.
        if drawn.kind == .stack {
            let ranks = Dictionary(uniqueKeysWithValues:
                state.stackingOrder(of: drawn.allWindowIds).enumerated().map { ($1, $0) })
            func rank(_ column: GuideInput.Column) -> Int {
                column.windows.first.flatMap { ranks[$0.id] } ?? -1
            }
            columns.sort { rank($0) < rank($1) }
        }
        let placed = Set(state.workspaces[shown].allWindowIds)
        let passing = frames.keys.sorted().filter { !placed.contains($0) }
            .compactMap { GuideInput.Window(state, $0) }

        // Only the display holding focus draws the ring, and what it holds includes its pins.
        let mine = Set(owned.flatMap { state.workspaces[$0].allWindowIds })
            .union(metrics.pins.values.map(\.window))
        let focus = state.world.focusedWindow.flatMap { mine.contains($0) ? $0 : nil }

        self.init(workingArea: metrics.workingArea, columns: columns, passing: passing,
                  frames: frames, focus: focus,
                  focusDisplacement: state.motion.focusRingDisplacement,
                  divides: drawn.kind == .strip)
    }
}

extension GuideInput.Window {
    fileprivate init?(_ state: State, _ id: WindowId) {
        guard let window = state.world.windows[id] else { return nil }
        self.init(id: id, bundleId: window.bundleId)
    }
}

/// A small projection of `State`, so an `axLanded` or a title change can't summon a guide.
public struct GuideTrigger: Equatable, Sendable {
    public struct Column: Equatable, Sendable {
        public let id: ColumnId
        public let windows: [WindowId]
    }

    public let focused: WindowId?
    public let workspace: WorkspaceName
    public let columns: [Column]
    /// The scroll's target, which moves once per command, not its current value.
    public let offset: Double

    /// `focused` is this display's too: focus moving on another screen mustn't summon this one's guide.
    public init?(state: State, monitor: MonitorId) {
        guard let shown = state.monitors.shown(on: monitor) else { return nil }
        let mine = Set(state.monitors.owned(of: monitor).flatMap { state.workspaces[$0].allWindowIds })
            .union(state.world.pinBands(on: monitor).values.map(\.window))
        focused = state.world.focusedWindow.flatMap { mine.contains($0) ? $0 : nil }
        workspace = shown
        columns = state.workspaces[shown].columns.map { .init(id: $0.id, windows: $0.windowIds) }
        offset = state.motion.offset(of: monitor).target
    }
}
