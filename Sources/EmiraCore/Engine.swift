import Foundation
import EmiraMotion

/// What a display's pin gate holds back until the pin is on top.
public enum OwedFocus: Sendable, Equatable, Codable {
    case window(WindowId)
    case nothing
}

public struct State: Sendable, Equatable, Codable {
    public var world: World
    public var workspaces: Workspaces
    public var monitors: Monitors
    public var motion: Motion
    public var config: Config
    public var pointer: Pointer
    public var drag: Drag
    public var trackpadScroll: TrackpadScroll
    /// Bottom to top.
    public var hoists: [HoistBinding]
    public var peeks: [PeekBinding] = []
    /// Bottom to top. A display holding its set keeps its entry while its neighbour's moves on.
    public var scrims: [MonitorId: [ScrimBinding]] = [:]
    public var tarps: [MonitorId: Tarp] = [:]
    /// The displays showing a full-screen window's Space rather than their desktop.
    public var unshownDesktops: Set<MonitorId> = []
    /// Here rather than on the session because every exit owes it, and a cover that timed out, was
    /// abandoned or lost its display can't say so.
    public var owedFocus: [MonitorId: OwedFocus] = [:]
    /// The pins, and an open drawer, each display's cover is cut around. Absent means flush with the
    /// display.
    public var coverClearing: [MonitorId: [PinnedFrame]] = [:]
    public var openDrawer: OpenDrawer?

    public var layout: Layout {
        get { workspaces[monitors.shown] }
        set { workspaces[monitors.shown] = newValue }
    }

    public init(config: Config = Config()) {
        self.world = World()
        self.workspaces = Workspaces(kind: config.defaultLayout)
        self.monitors = Monitors()
        self.motion = Motion(viewportOffset: 0, params: config.spring)
        self.config = config
        self.pointer = Pointer()
        self.drag = .idle
        self.trackpadScroll = .idle
        self.hoists = []
    }

    public init(world: World, workspaces: Workspaces, motion: Motion, config: Config,
                monitors: Monitors = Monitors(), pointer: Pointer = Pointer(), drag: Drag = .idle,
                trackpadScroll: TrackpadScroll = .idle) {
        self.world = world
        self.workspaces = workspaces
        self.monitors = monitors
        self.motion = motion
        self.config = config
        self.pointer = pointer
        self.drag = drag
        self.trackpadScroll = trackpadScroll
        self.hoists = []
    }

    public init(world: World, layout: Layout, motion: Motion, config: Config,
                pointer: Pointer = Pointer(), drag: Drag = .idle,
                trackpadScroll: TrackpadScroll = .idle) {
        self.init(world: world,
                  workspaces: Workspaces(showing: .first, strips: [.first: layout]),
                  motion: motion, config: config, pointer: pointer, drag: drag,
                  trackpadScroll: trackpadScroll)
    }

    /// Newcomers join the acting display's strip beside `anchor`. Run at the top of every event but a
    /// tick, so a handler starts from strips that match `World`.
    mutating func reconcileTiling(insertingAfter anchor: WindowId? = nil) {
        workspaces.reconcile(tiledWindowIds: world.tiledWindowIds, away: world.awayWindowIds,
                             onto: monitors.shown, insertingAfter: anchor)
    }

    /// `nil` for a display that isn't attached. The corrections and park floors are the whole
    /// desktop's: a window carries what it answered from one display to another.
    public func metrics(of id: MonitorId) -> LayoutMetrics? {
        guard let monitor = world.monitor(id) else { return nil }
        return LayoutMetrics(
            config: config,
            display: monitor.name,
            workingArea: monitor.workingArea,
            heightSelections: workspaces.heightSelections,
            heightOverrides: workspaces.heightOverrides,
            corrections: world.corrections,
            parkFloors: world.parkFloors,
            parkingLot: ParkingLot(among: world.monitors),
            pins: world.pinBands(on: id),
            neighbourhood: Neighbourhood(frame: monitor.frame,
                                         others: world.monitors.filter { $0.id != id }.map(\.frame)),
            fullScreen: world.fullScreen)
    }

    public func metrics() -> LayoutMetrics? {
        monitors.focused.flatMap(metrics(of:))
    }

    public func acting() -> (monitor: MonitorId, metrics: LayoutMetrics)? {
        guard let monitor = monitors.focused, let metrics = metrics(of: monitor) else { return nil }
        return (monitor, metrics)
    }

    public var viewport: Viewport { motion.viewport(of: monitors.focused) }

    // Resolving a reference

    public func resolve(_ ref: WorkspaceRef) -> WorkspaceName {
        workspaces.resolve(ref, from: monitors.shown, within: monitors.reachable)
    }

    public func resolve(_ ref: MonitorRef) -> MonitorId? {
        let ids = monitors.ids
        guard let acting = monitors.focused, let here = ids.firstIndex(of: acting) else { return nil }
        switch ref {
        case .index(let n):     return ids[min(max(n - 1, 0), ids.count - 1)]
        case .next:             return ids[min(here + 1, ids.count - 1)]
        case .previous:         return ids[max(here - 1, 0)]
        case .nextWrapping:     return ids[(here + 1) % ids.count]
        case .previousWrapping: return ids[(here + ids.count - 1) % ids.count]
        case .direction(let d): return nearestMonitor(from: acting, towards: d) ?? acting
        }
    }

    private func nearestMonitor(from origin: MonitorId, towards d: Direction) -> MonitorId? {
        guard let from = world.monitor(origin)?.frame.center else { return nil }
        var best: (id: MonitorId, primary: Double, cross: Double)?
        // Enumeration order, with a strict comparison, so the earliest display wins every tie.
        for id in monitors.ids where id != origin {
            guard let centre = world.monitor(id)?.frame.center else { continue }
            // Core `y` grows *downward*, so `up` is the negative side of it.
            let along = d == .left || d == .up ? -1.0 : 1.0
            let primary = along * (d.axis == .horizontal ? centre.x - from.x : centre.y - from.y)
            let cross = abs(d.axis == .horizontal ? centre.y - from.y : centre.x - from.x)
            guard primary > 0 else { continue }
            guard let current = best else { best = (id, primary, cross); continue }
            if (primary, cross) < (current.primary, current.cross) { best = (id, primary, cross) }
        }
        return best?.id
    }

    public var transition: TransitionSession? { motion.transition(of: monitors.focused) }

    /// A covered display is laid out at its scroll's end and every other at rest: behind a cover the
    /// reals belong where the motion is going.
    public func placements() -> [StripPlacement] {
        let shown = Set(monitors.shownWorkspaces)
        return workspaces.placementOrder(shown: monitors.shownWorkspaces).compactMap { name in
            // Unreachable while every materialized address has a display; an orphan is laid out on the
            // acting one rather than trapping.
            guard let owner = monitors.monitor(of: name) ?? monitors.focused,
                  let metrics = metrics(of: owner) else { return nil }
            let live = motion.offset(of: owner)
            return StripPlacement(name: name, metrics: metrics,
                                  scrollOffset: shown.contains(name)
                                      ? (motion.isCovered(on: owner) ? live.target : live.current)
                                      : nil)
        }
    }

    /// Includes the cover's scope: a window that left this display's strips mid-transition is still
    /// sliding on its layers.
    public func contents(of id: MonitorId) -> MonitorContents {
        var windows: Set<WindowId> = []
        var columns: Set<ColumnId> = []
        for name in monitors.owned(of: id) {
            for column in workspaces[name].columns {
                columns.insert(column.id)
                windows.formUnion(column.windowIds)
            }
        }
        windows.formUnion(motion.transition(of: id)?.windows ?? [])
        return MonitorContents(windows: windows, columns: columns)
    }

    /// A report that changes nothing leaves every cover up: `screensChanged` also arrives redundantly,
    /// and a cover torn down mid-raise would let the reals move in the open. Returns the displays owed
    /// an `endTransition`.
    @discardableResult
    public mutating func setMonitors(_ infos: [MonitorInfo]) -> [MonitorId] {
        defer { dropStrandedLatch() }
        let moved = !describesSameDisplays(as: infos)
        if moved { bankViewports() }
        // Read before the report is folded: after it `World` holds the new main, and a departed display
        // can't say what it was showing.
        let wasMain = world.mainMonitor
        let wasActing = (monitors.focused, monitors.shown)
        world.setMonitors(infos)
        monitors.reconcile(materialized: workspaces.materialized, occupied: workspaces.occupied,
                           infos: infos)
        followMainDisplay(from: wasMain, acting: wasActing)
        materializeShown()
        let departed = motion.reconcile(infos.map(\.id))
        // A departed display's pin goes to the acting display, evicting the pin on that side.
        let attached = Set(infos.map(\.id))
        world.rehomePins(attached: attached, onto: monitors.focused)
        // The shell rebuilds a returning display's surfaces empty, so a kept record would diff equal and
        // never be sent.
        coverClearing = coverClearing.filter { attached.contains($0.key) }
        scrims = scrims.filter { attached.contains($0.key) }
        guard moved else { return departed }
        let surviving = motion.transitioningMonitors
        for monitor in surviving { motion.closeTransition(on: monitor) }
        resumeViewports()
        return departed + surviving
    }

    private mutating func followMainDisplay(from wasMain: MonitorId?,
                                            acting: (monitor: MonitorId?, shown: WorkspaceName)) {
        // No previous main is boot or the end of a zero-display gap, which `Monitors.reconcile` has
        // already answered.
        guard let wasMain, let main = world.mainMonitor, main != wasMain,
              acting.monitor == wasMain else { return }
        // The menu bar moved onto the screen the user was already on: nothing travels.
        guard monitors.shown(on: main) != acting.shown else { monitors.focus(main); return }
        if monitors.record(wasMain) != nil {
            monitors.exchange(acting.shown, to: main, with: wasMain)
        } else {
            show(acting.shown, on: main)
        }
        monitors.focus(main)
    }

    // Tearing a session down

    /// Returns the seconds the cover takes to dissolve.
    @discardableResult
    public mutating func closeTransition(on id: MonitorId?) -> Double {
        defer { dropStrandedLatch() }
        return motion.closeTransition(on: id)
    }

    /// Refuses once the cover is up, and the trackpad latch then stays.
    public mutating func abortTransition(on id: MonitorId?) {
        motion.abortTransition(on: id)
        dropStrandedLatch()
    }

    /// A latch outliving its cover would drive a viewport with nothing to hide or paint it. It reads the
    /// display the latch names, not the one closed, so it holds for every exit.
    private mutating func dropStrandedLatch() {
        guard case .dragging(let held) = trackpadScroll,
              !motion.isTransitioning(on: held) else { return }
        trackpadScroll = .idle
    }

    /// A reconfiguration is a workspace switch on every display, so each banks its scroll before the
    /// containers move, while it can still say what it shows. At the target, because the covers the
    /// reconfiguration closes snap to it.
    private mutating func bankViewports() {
        for id in monitors.ids {
            guard let shown = monitors.shown(on: id) else { continue }
            workspaces[scrollOffsetOf: shown] = motion.offset(of: id).target
        }
    }

    private mutating func resumeViewports() {
        for id in monitors.ids {
            guard let shown = monitors.shown(on: id) else { continue }
            motion.snapViewport(to: workspaces[scrollOffsetOf: shown], on: id)
        }
    }

    private func describesSameDisplays(as infos: [MonitorInfo]) -> Bool {
        world.monitors.count == infos.count
            && zip(world.monitors, infos).allSatisfy {
                $0.id == $1.id && $0.frame == $1.frame && $0.struts == $1.struts
                    && $0.isMain == $1.isMain && $0.name == $1.name
            }
    }

    /// The display `name` is taken from shows another address, which may need materializing too.
    public mutating func show(_ name: WorkspaceName, on id: MonitorId? = nil) {
        monitors.show(name, on: id ?? monitors.focused, occupied: workspaces.occupied)
        materializeShown()
    }

    /// Every cross-strip query assumes a shown address has a strip.
    private mutating func materializeShown() {
        for name in monitors.shownWorkspaces { workspaces.materialize(name) }
    }

    @discardableResult
    public mutating func move(window: WindowId, to destination: WorkspaceName,
                              insertingAfter anchor: WindowId?) -> LayoutEdit {
        let edit = workspaces.move(window: window, to: destination, insertingAfter: anchor)
        guard edit.moved else { return edit }
        monitors.assign(destination)
        return edit
    }

    /// Only on strips whose population changed: the rule is a seed, and elsewhere it would override a
    /// width the user has since chosen.
    mutating func applySoloFullscreen(on names: WorkspaceName...) {
        for name in names { workspaces[name].applySoloFullscreen(config.fullscreenWhenAlone) }
    }

    /// For `configChanged` alone, where the setting itself moved.
    mutating func applySoloFullscreenEverywhere() {
        for name in workspaces.materialized {
            workspaces[name].applySoloFullscreen(config.fullscreenWhenAlone)
        }
    }
}

public enum Engine {

    /// The post-passes after `fold` derive what no single path into it can see, such as focus moving.
    /// The hide runs before the warp because it reads `effects.isEmpty` as whether the command did
    /// anything, and a warp would answer yes.
    public static func reduce(_ state: State, _ event: Event) -> (State, [Effect]) {
        var (next, effects) = fold(state, event)
        // First: a drawer focus has left closes here, and the cover it opens is one the passes below read.
        settleDrawer(on: event, into: &next, effects: &effects)
        // Ahead of the pointer passes, so it rides in the raise's own presentation run and
        // `CATransaction`: a cover on the glass a frame before its cut would draw over the pin.
        settleCoverClearing(into: &next, effects: &effects)
        settleFocusOnNothing(on: event, from: state, in: next, effects: &effects)
        settleGatedFocus(into: &next, effects: &effects)
        raiseDrawerFloats(next, effects: &effects)
        trackFocusRing(from: state, into: &next)
        hidePointer(on: event, into: &next, effects: &effects)
        warpPointer(on: event, from: state, into: &next, effects: &effects)
        settleHoists(into: &next, effects: &effects)
        settlePeeks(into: &next, effects: &effects)
        settleScrims(on: event, from: state, into: &next, effects: &effects)
        return (next, effects)
    }

    /// Commands only: where a departure leaves focus is macOS's to answer, and its report may already
    /// be on the way.
    private static func settleFocusOnNothing(on event: Event, from before: State, in after: State,
                                             effects: inout [Effect]) {
        guard case .command = event, before.world.focusedWindow != nil,
              after.world.focusedWindow == nil, let monitor = after.monitors.focused else { return }
        effects.append(.focusNothing(monitor))
    }

    /// A debt whose session has gone falls due at once, which is how every exit pays it.
    private static func settleGatedFocus(into s: inout State, effects: inout [Effect]) {
        // A gate holds only focus landing on its own display: nothing elsewhere can be drawn over its pin.
        for monitor in s.monitors.ids where s.motion.isGatingFocus(on: monitor) {
            let held = effects.compactMap { gatedFocus($0, on: monitor, in: s) }
            guard let owed = held.last else { continue }
            effects.removeAll { gatedFocus($0, on: monitor, in: s) != nil }
            s.owedFocus[monitor] = owed
        }
        for (monitor, owed) in s.owedFocus.sorted(by: { $0.key < $1.key }) {
            guard !s.motion.isGatingFocus(on: monitor) else { continue }
            s.owedFocus[monitor] = nil
            switch owed {
            case .window(let id):
                guard s.world.windows[id] != nil else { continue }
                // The core already holds this focus, so its echo won't rank the window: the activation is
                // recorded here.
                s.world.noteActivation(id)
                effects.append(.focus(id))
            case .nothing:
                // A report that has since put focus on a window is newer than the debt.
                guard s.world.focusedWindow == nil else { continue }
                effects.append(.focusNothing(monitor))
            }
        }
    }

    private static func gatedFocus(_ effect: Effect, on monitor: MonitorId, in s: State) -> OwedFocus? {
        switch effect {
        case .focus(let id) where host(s, holding: id) == monitor: return .window(id)
        case .focusNothing(let display) where display == monitor:  return .nothing
        default:                                                   return nil
        }
    }

    /// A pin the session is drawing isn't cleared for: its frame is moving, so it's a stand-in like any
    /// other window. An open drawer is held clear as a pin is, so the strip moves under it.
    private static func settleCoverClearing(into s: inout State, effects: inout [Effect]) {
        // Only while the cover has layers: grown back at `endTransition`, it would draw a stand-in that
        // scrolled off the near end over the pin for the length of the fade.
        for monitor in s.monitors.ids where s.motion.hasLayers(on: monitor) {
            guard let metrics = s.metrics(of: monitor) else { continue }
            let scope = Set(s.motion.transition(of: monitor)?.windows ?? [])
            var clear = metrics.pinFrames.filter { !scope.contains($0.window) }
            if let open = s.openDrawer, open.monitor == monitor, let window = s.openDrawerWindow,
               !scope.contains(window), s.world.placedOnScreen.contains(window),
               let frame = s.world.windows[window]?.frame {
                clear.append(PinnedFrame(window: window, frame: frame))
            }
            guard clear != s.coverClearing[monitor] ?? [] else { continue }
            s.coverClearing[monitor] = clear.isEmpty ? nil : clear
            effects.append(.setCoverClearing(monitor, clear))
        }
    }

    private static func settleHoists(into s: inout State, effects: inout [Effect]) {
        let next = s.hoistBindings()
        guard next != s.hoists else { return }
        s.hoists = next
        effects.append(.setHoists(next))
    }

    /// A covered display's peeks change in the batch that teleports its reals, under the cover.
    private static func settlePeeks(into s: inout State, effects: inout [Effect]) {
        let next = s.peekBindings()
        guard next != s.peeks else { return }
        s.peeks = next
        effects.append(.setPeeks(next))
    }

    /// A set goes again unchanged once its desktop has settled under it, so the shell recuts.
    private static func settleScrims(on event: Event, from old: State, into s: inout State,
                                     effects: inout [Effect]) {
        let fresh = s.scrimBindings()
        let freshTarps = s.tarp()
        // Only with nothing in flight: a landing still to come recuts this desktop anyway.
        let placedItself = if case .windowSelfPlaced(let id) = event {
            s.world.inFlight.isEmpty && standsWhereItPlacedItself(s, id)
        } else { false }
        let restacked = Self.restacked(by: event, from: old, into: s)

        // Ungated by the cover, unlike a set: a desktop leaves the screen when macOS takes it away.
        let unshown = s.desktopsUnderFullScreen()
        var sets = unshown.symmetricDifference(s.unshownDesktops).sorted()
            .map { Effect.setDesktopShown($0, !unshown.contains($0)) }
        s.unshownDesktops = unshown
        for monitor in s.monitors.ids {
            guard s.motion.mayPlace(on: monitor),
                  s.motion.isCovered(on: monitor) || !s.world.hasWritesInFlight(on: monitor)
            else { continue }
            let settled = placedItself || restacked == monitor
                || (old.world.hasWritesInFlight(on: monitor) && !s.world.hasWritesInFlight(on: monitor))
            let tarp = freshTarps[monitor]
            // Ahead of the veils, so the plane holds the tarp before it reads the desktop for both.
            if tarp != s.tarps[monitor] || (tarp != nil && settled) {
                s.tarps[monitor] = tarp
                sets.append(.setTarp(monitor, tarp))
            }
            let next = fresh[monitor] ?? []
            let changed = next != s.scrims[monitor] ?? []
            // A set that draws nothing has no geometry to recut.
            guard changed || (!next.isEmpty && settled) else { continue }
            s.scrims[monitor] = next.isEmpty ? nil : next
            // A hand's lift takes away veils cut around a window that is already moving, and a set the
            // desktop merely settled under moves no veil at all: both go at once.
            sets.append(.setScrims(monitor, next,
                                   changed && s.drag.subject == nil ? .dissolve : .cut,
                                   moving: movingWindows(s, on: monitor)))
        }
        guard !sets.isEmpty else { return }

        // Ahead of a dismissal in the same batch, so a recut is painted while the cover still hides it.
        let dismissal = effects.firstIndex { if case .endTransition = $0 { true } else { false } }
        effects.insert(contentsOf: sets, at: dismissal ?? effects.endIndex)
    }

    /// The display a window off the layout reached or left the glass on in this event. It moves no veil,
    /// so no set changes for it, but a mask was cut around it or now has to be.
    private static func restacked(by event: Event, from old: State, into s: State) -> MonitorId? {
        let id: WindowId
        switch event {
        case .windowCreated(let snapshot): id = snapshot.id
        case .windowDestroyed(let window), .windowMinimized(let window), .windowDeminimized(let window),
             .windowHidden(let window), .windowUnhidden(let window), .windowShown(let window, _):
            id = window
        default: return nil
        }
        guard !old.world.participatesInTiling(id), !s.world.participatesInTiling(id),
              old.world.isOnScreen(id) != s.world.isOnScreen(id),
              let frame = (s.world.windows[id] ?? old.world.windows[id])?.frame
        else { return nil }
        return s.world.monitor(drawing: frame)
    }

    /// The windows whose place the window server may not have caught up with. While a cover holds its
    /// stand-ins, its whole scope counts: the server trails an `axLanded`.
    private static func movingWindows(_ s: State, on monitor: MonitorId) -> Set<WindowId> {
        var moving = Set(s.world.inFlight.filter { $0.value.contains(monitor) }.keys)
        if s.motion.hasLayers(on: monitor) {
            moving.formUnion(s.motion.transition(of: monitor)?.windows ?? [])
        }
        return moving
    }

    /// Gated on a command that emitted something, never on what moved: focus crossing two columns
    /// already on screen moves nothing. The setting going off unhides here, the one exit the mouse can't
    /// supply.
    private static func hidePointer(on event: Event, into s: inout State, effects: inout [Effect]) {
        guard s.config.hidesPointer else {
            guard s.pointer.isCursorHidden else { return }
            s.pointer.isCursorHidden = false
            effects.append(.setCursorHidden(false))
            return
        }
        guard case .command = event, !s.pointer.isCursorHidden, !effects.isEmpty else { return }
        s.pointer.isCursorHidden = true
        effects.insert(.setCursorHidden(true), at: 0)
    }

    /// The event's source decides whether a visit is owed, never whether it's paid. Every focus change
    /// re-decides the debt, even one the setting declines, or an older visit would aim the pointer at a
    /// window focus has left.
    private static func warpPointer(on event: Event, from before: State, into s: inout State,
                                    effects: inout [Effect]) {
        // The setting going off cancels a visit already owed, not only the next.
        guard s.config.pointerFollowsFocus != .off else { return s.pointer.pendingWarp = nil }
        // A trackpad lift's focus change is the hand's own, as a hover's is.
        var pointerCaused = false
        switch event {
        case .pointerEntered, .trackpadScrollEnded: pointerCaused = true
        default: break
        }
        if before.world.focusedWindow != s.world.focusedWindow {
            // A cascade owes no visit: a warp would jitter the cursor within the same rectangle on every
            // focus change.
            let arriving = s.world.focusedWindow.flatMap { isCascade(s, holding: $0) ? nil : $0 }
            s.pointer.pendingWarp = s.config.pointerFollowsFocus.warps(pointerCaused: pointerCaused)
                ? arriving : nil
        }
        guard let owed = s.pointer.pendingWarp, revealHasReached(owed, in: s) else { return }
        // Dropped whether or not it's paid: a window that closed, parked or left the screen under the
        // cover isn't one to send the pointer to.
        s.pointer.pendingWarp = nil
        guard s.world.isOnScreen(owed), let metrics = s.metrics(),
              let frame = s.world.windows[owed]?.frame,
              // Clamped into the working area, so a column only half revealed at the viewport's edge
              // takes the pointer to the part of itself the user can actually see.
              let target = frame.intersection(metrics.workingArea) else { return }
        effects.append(.warpPointer(into: target))
    }

    /// Geometry it can't resolve (a float, a parked column, no display) reads as reached: none of them is
    /// travelling, and the payment's own guard drops a visit with nowhere to go.
    private static func revealHasReached(_ owed: WindowId, in s: State) -> Bool {
        if let open = s.openDrawer, s.world.drawers[open.name] == owed {
            return drawerHasReached(owed, open, in: s)
        }
        let home = s.workspaces.workspace(of: owed) ?? s.monitors.shown
        guard let display = s.monitors.monitor(of: home) else { return true }
        switch s.motion.phase(of: display) {
        case .idle:
            return true
        // No real window has moved yet, so there's no destination to measure against.
        case .capturing, .raising:
            return false
        case .covered:
            guard let metrics = s.metrics(of: display), let frame = s.world.windows[owed]?.frame,
                  let target = frame.intersection(metrics.workingArea),
                  let presented = naturalFrame(s, of: owed, on: display,
                                               widths: s.motion.currentColumnWidths) else { return true }
            return presented.displaced(by: s.motion.displacement(of: owed)).contains(target.center)
        }
    }

    /// A drawer's window stands at its nub until the teleport, so it has arrived only once it's placed
    /// and its picture covers where the pointer will land.
    private static func drawerHasReached(_ owed: WindowId, _ open: OpenDrawer, in s: State) -> Bool {
        switch s.motion.phase(of: open.monitor) {
        case .idle:
            return s.world.placedOnScreen.contains(owed)
        case .capturing, .raising:
            return false
        case .covered:
            guard s.world.placedOnScreen.contains(owed),
                  let target = s.drawerTarget(open.name, owed, on: open.monitor) else { return false }
            return target.displaced(by: s.motion.displacement(of: owed)).contains(target.center)
        }
    }

    /// Both frames are read at `scrollOffset: 0`, so the scroll cancels out of the delta. The ring rides
    /// the trip that moved focus, and lands at once where that trip snaps; with no cover it travels all
    /// the same, being emira's own panel.
    private static func trackFocusRing(from before: State, into after: inout State) {
        guard after.config.guide.preview.enabled else { return after.motion.clearFocusRing() }
        guard before.world.focusedWindow != after.world.focusedWindow else { return }
        guard after.world.focusedWindow != nil,
              after.config.animates(trip(from: before, to: after)) else { return after.motion.clearFocusRing() }
        // Each read is its own acting display's, so when focus crosses displays the ring flies in from
        // the one it left.
        guard let metrics = after.metrics(), let old = before.metrics() else { return }
        let now = after.workspaces.naturalFrames(shown: after.monitors.shown,
                                                 among: after.monitors.owned, scrollOffset: 0,
                                                 metrics: metrics)
        guard let arriving = after.world.focusedWindow.flatMap({ now[$0] }) else { return }
        let was = before.workspaces.naturalFrames(shown: before.monitors.shown,
                                                  among: before.monitors.owned, scrollOffset: 0,
                                                  metrics: old)
        guard let leaving = before.world.focusedWindow.flatMap({ was[$0] }) else { return }
        after.motion.nudgeFocusRing(by: leaving.delta(from: arriving), params: after.config.spring)
    }

    /// The trip an event made, for what rides it rather than drives it: a switch on any display wins, then
    /// a drawer opening or closing.
    private static func trip(from before: State, to after: State) -> Trip {
        let switched = after.monitors.ids.contains { id in
            before.monitors.shown(on: id).map { $0 != after.monitors.shown(on: id) } ?? false
        }
        if switched { return .workspace }
        return before.openDrawer != after.openDrawer ? .drawer : .window
    }

    /// Whether a trip moves on a cover. Without one nothing is drawn to move, so it lands at once.
    static func animates(_ s: State, _ trip: Trip) -> Bool {
        s.config.coverMode.covers && s.config.animates(trip)
    }

    static func pinches(_ s: State, _ trip: Trip) -> Bool {
        s.config.coverMode.covers && s.config.pinches(trip)
    }

    private static func fold(_ state: State, _ event: Event) -> (State, [Effect]) {
        var s = state
        // A tick changes no membership and runs at the refresh rate; everything else starts reconciled.
        if case .tick = event {} else { s.reconcileTiling() }
        switch event {

        case .command(let command):
            // A command while three fingers are down wins: the viewport has one author, and the samples
            // and the lift behind it find `.idle`.
            s.trackpadScroll = .idle
            // NB: bind effects to a local before returning. `(s, reduceCommand(&s, …))` would read
            // `s` (tuple element 0) *before* the `&s` call mutates it, returning stale state.
            let effects = reduceCommand(&s, command)
            return (s, effects)

        case .tick(let dt):
            // The ring runs outside a cover, so it advances here and never in `advance`, which must not
            // move the strip before the cover is up.
            s.motion.advanceFocusRing(by: dt)
            // A display still capturing isn't advanced: its seeds mustn't decay before its cover raises
            // onto them.
            let covered = s.motion.coveredMonitors.map { (monitor: $0, contents: s.contents(of: $0)) }
            guard !covered.isEmpty else { return (s, []) }
            // A settled display would only repeat its last frame. One under the hand is the exception:
            // the drain wrote its offset outright, so there's a new frame that `isSettled` calls done.
            let moving = covered.filter {
                !s.motion.isSettled(on: $0.monitor, holding: $0.contents)
                    || s.trackpadScroll.holds($0.monitor)
            }
            var effects: [Effect] = []
            if !moving.isEmpty {
                s.motion.advance(by: dt, on: moving.map(\.monitor),
                                 holding: moving.map(\.contents).reduce(MonitorContents()) { $0.union($1) })
                for entry in moving { effects += emitLayerFrames(s, on: entry.monitor) }
            }
            for entry in covered { effects += maybeCloseTransition(&s, on: entry.monitor,
                                                                   holding: entry.contents) }
            return (s, effects)

        // Truth-plane observations

        case .windowCreated(let snapshot):
            let effects = handleWindowCreated(&s, snapshot)
            return (s, effects)

        case .windowDestroyed(let id):
            let effects = s.world.drawer(holding: id) != nil
                ? departFromDrawer(&s, id) { $0.world.remove(id) }
                : departFromLayout(&s, id) { $0.world.remove(id) }
            return (s, effects)

        case .dragBegan:
            // Unguarded: only something moving under the press says a drag is on, and a fresh press
            // restarts the question.
            s.drag = .armed
            return (s, [])

        case .windowFrameChanged(let id, let frame):
            // Usually a live drag, so not fought here: `dragEnded` re-asserts the layout or adopts the
            // size, and a drift no hand drew is answered at `windowSelfPlaced`.
            let drifted = driftedUnderHand(s, id, frame)
            let grabbed = s.world.windows[id]?.frame
            s.world.updateFrame(id, to: frame)
            if drifted, let grabbed { s.drag = .subject(id, from: grabbed) }
            return (s, [])

        case .windowSelfPlaced(let id):
            // A window off the strip is the app's to place, and a float that resized itself has drawn
            // exactly what it is entitled to draw.
            guard !standsWhereItPlacedItself(s, id) else { return (s, []) }
            // The pass diffs, so a window already back where it belongs costs no write.
            let effects = reassertTruthPlane(&s)
            return (s, effects)

        case .dragReleased:
            // A press that moved nothing is over; one that latched a subject is not, since the subject's
            // frames drain for some milliseconds afterwards and `dragEnded` is what reads them.
            if s.drag.isArmed { s.drag = .idle }
            return (s, [])

        case .dragEnded:
            let effects = handleDragEnded(&s)
            return (s, effects)

        case .pointerEntered(let id):
            let effects = handlePointerEntered(&s, id)
            return (s, effects)

        case .hoistClicked(let id):
            let effects = handleHoistClicked(&s, id)
            return (s, effects)

        case .stackRead(let id, let over):
            foldStackRead(&s, id, over: over)
            return (s, [])

        case .peekClicked(let id):
            let effects = handlePeekClicked(&s, id)
            return (s, effects)

        case .trackpadScrollBegan:
            let effects = beginTrackpadScroll(&s)
            return (s, effects)

        case .trackpadScrolled(let travel):
            let effects = driveTrackpadScroll(&s, by: travel)
            return (s, effects)

        case .trackpadScrollEnded(let velocity):
            let effects = endTrackpadScroll(&s, velocity: velocity)
            return (s, effects)

        case .pointerWoke:
            // A wake with nothing hidden is the ordinary way the shell's anchor and this flag resynchronize.
            guard s.pointer.isCursorHidden else { return (s, []) }
            s.pointer.isCursorHidden = false
            return (s, [.setCursorHidden(false)])

        case .appActivated:
            guard s.pointer.isCursorHidden else { return (s, []) }
            return (s, [.setCursorHidden(true)])

        case .focusChanged(let id, let origin):
            let effects = handleFocusChanged(&s, id, origin)
            return (s, effects)

        case .windowMinimized(let id), .windowHidden(let id):
            let hiding = if case .windowHidden = event { true } else { false }
            let effects = handleWindowAway(&s, id, hiding: hiding)
            return (s, effects)

        case .windowFullScreen(let id, let on):
            let effects = handleWindowFullScreen(&s, id, on)
            return (s, effects)

        case .windowShown(let id, let shown):
            s.world.setShown(id, shown)
            return (s, [])

        case .windowDeminimized(let id), .windowUnhidden(let id):
            let focusing = if case .windowDeminimized = event { true } else { false }
            let effects = s.world.drawer(holding: id) != nil
                ? returnToDrawer(&s, id, focusing: focusing) { $0.world.setMinimized(id, false) }
                : returnFromAway(&s, id, focusing: focusing) { $0.world.setMinimized(id, false) }
            return (s, effects)

        case .configChanged(let config):
            s.config = config
            // `Motion` seeds the spring only at construction.
            s.motion.setSpring(config.spring)
            s.workspaces.defaultKind = config.defaultLayout
            s.applySoloFullscreenEverywhere()
            if let focused = s.world.focusedWindow {
                let effects = reveal(&s, focused, center: config.centerFocusedColumn)
                return (s, effects)
            }
            let effects = reassertTruthPlane(&s)
            return (s, effects)

        case .screensChanged(let infos):
            // A dismissal is the one call safe for a display that's gone.
            let abandoned = s.setMonitors(infos).map { Effect.endTransition($0, fade: Motion.snappedFade) }
            // Re-homing a stranded pin can evict the one already on that side back onto a strip.
            s.reconcileTiling()
            if let focused = s.world.focusedWindow {
                let effects = revealAcrossDisplays(&s, focused) ?? reveal(&s, focused,
                                                                         center: s.config.centerFocusedColumn)
                return (s, abandoned + effects)
            }
            let effects = reassertTruthPlane(&s)
            return (s, abandoned + effects)

        // Effect feedback

        case .captureReady(let id):
            s.motion.markCaptured(id)
            var effects: [Effect] = []
            for monitor in s.motion.transitioningMonitors {
                if s.motion.isReadyToRaise(on: monitor) {
                    s.motion.raiseCover(on: monitor, focused: s.world.focusedWindow)
                    guard let session = s.motion.transition(of: monitor) else { continue }
                    effects.append(.beginTransition(monitor, session.bindings))
                    effects += elevationEffects(s, on: monitor)   // z-order the bindings can't express
                    // A layer starts at its capture-time frame, which is wrong for a column filmed at its
                    // park sliver.
                    effects += emitLayerFrames(s, on: monitor)
                } else if s.motion.isReadyToExtend(on: monitor) {
                    let added = s.motion.extendCover(on: monitor)
                    guard !added.isEmpty else { continue }
                    // The `setLayerFrame`s ride along so a newcomer's layer is created *and* positioned
                    // in one `CATransaction`; the re-elevation does because `extendCover` appends on top.
                    effects += [.extendCover(monitor, added)] + elevationEffects(s, on: monitor)
                        + emitLayerFrames(s, on: monitor)
                }
            }
            return (s, effects)

        case .captureRefreshed(let id):
            // No gate reads this. A window with no layer yet needs nothing: the raise reads the store.
            return (s, s.motion.layerIds(for: id).map { .refreshLayer($0) })

        case .coverOnScreen(let monitor):
            // Gated on the phase rather than `isCovered`: the teleport replaces the session's landing
            // wait, so a repeated report would free sets still in flight.
            guard s.motion.phase(of: monitor) == .raising else { return (s, []) }
            s.motion.confirmCover(on: monitor)
            // Whichever of this and `focusConfirmed` arrives last fires the teleport.
            guard s.motion.mayPlace(on: monitor) else { return (s, []) }
            let effects = teleportBehindCover(&s, on: monitor)
            return (s, effects)

        case .focusConfirmed(let id):
            // Edge-triggered on the gate opening, so a late duplicate answer doesn't teleport again.
            var effects: [Effect] = []
            for monitor in s.motion.transitioningMonitors {
                let wasGated = !s.motion.isPinCleared(on: monitor)
                s.motion.confirmPin(id, on: monitor)
                guard wasGated, s.motion.isPinCleared(on: monitor) else {
                    effects += askNextPin(&s, on: monitor)      // another pin still to come forward
                    continue
                }
                guard s.motion.isCovered(on: monitor) else { continue }
                effects += teleportBehindCover(&s, on: monitor)
            }
            return (s, effects)

        case .coverUnavailable(let monitor):
            // Raising with no pixels would black out the display.
            guard s.motion.phase(of: monitor) == .capturing else { return (s, []) }
            s.abortTransition(on: monitor)          // snaps its viewport to its target
            let effects = reassertTruthPlane(&s)
            return (s, effects)

        case .axLanded(let id):
            s.world.noteLanded(id)
            s.motion.markLanded(id)
            let effects = closeSettledTransitions(&s)
            return (s, effects)

        case .placementCorrected(let id, let requested, let actual):
            let effects = handlePlacementCorrected(&s, id, requested: requested, actual: actual)
            return (s, effects)

        case .parkCorrected(let id, let requested, let actual):
            let effects = handleParkCorrected(&s, id, requested: requested, actual: actual)
            return (s, effects)

        case .axFailed(let id):
            s.world.markUnverified(id)
            s.world.noteLanded(id)
            s.motion.markLanded(id)
            let effects = closeSettledTransitions(&s)
            return (s, effects)

        case .holdTimeout(let monitor):
            guard s.motion.isTransitioning(on: monitor) else { return (s, []) }
            let fade = s.closeTransition(on: monitor)
            // A session that timed out before its cover was up moved nothing, so its reals still need
            // placing; for a covered one this writes nothing.
            let effects = reassertTruthPlane(&s)
            return (s, [.endTransition(monitor, fade: fade)] + effects)

        case .crossfadeDone(let monitor):
            // A command during the cross-fade opens a new cover, and the shape and the stills are then its.
            guard !s.motion.hasLayers(on: monitor) else { return (s, []) }
            var effects = keptStills(s, on: monitor)
            if s.coverClearing.removeValue(forKey: monitor) != nil {
                effects.append(.setCoverClearing(monitor, []))
            }
            return (s, effects)
        }
    }

    private static func handleWindowCreated(_ s: inout State, _ snapshot: WindowSnapshot) -> [Effect] {
        let before = strandedGeometry(&s)
        // Read before focus moves: the new column opens beside whatever had focus.
        let beside = tiledAnchor(s)
        // Two anchors on purpose. A column opens beside a column; the rules read the window the
        // arrival came *out of*, which is often in no column at all.
        let opener = arrivalOpener(s, of: snapshot)
        let anchor = arrivalAnchor(s, of: snapshot)
        s.world.insert(snapshot)
        // Before the guard: `float` can take a standard window off the strip or put a dialog on it.
        let rule = WindowRules.outcome(for: WindowArrival(snapshot, from: anchor),
                                       in: s.config.windowRules)
        // Only into an empty drawer: a second window of the app arrives as if the field weren't set.
        if let name = rule.drawer, s.world.drawers[name] == nil {
            s.world.setDrawer(name, snapshot.id)
            return arriveInDrawer(&s, snapshot, name)
        }
        if let float = rule.float { s.world.setFloating(snapshot.id, float) }
        // It opened on top, which off the strip nothing else records. `noteActivation`, not
        // `setFocus`: most dialogs and popovers take no focus.
        guard s.world.participatesInTiling(snapshot.id) else {
            if let opener { s.world.noteOpener(snapshot.id, openedOutOf: opener) }
            if s.world.isOnScreen(snapshot.id) { s.world.noteActivation(snapshot.id) }
            return []
        }
        if let assigned = rule.workspace, assigned != s.monitors.shown {
            return arriveOnWorkspace(&s, snapshot, at: assigned, width: rule.width)
        }
        s.world.setFocus(snapshot.id)
        guard !before.isEmpty else { return [] }   // no display known: nothing to place
        // A boot adoption is silent: announcing focus for each window of a scan would activate every
        // app on the machine in turn.
        return arriveOnLayout(&s, snapshot.id, beside: beside, old: before,
                              width: rule.width, keepingWidth: snapshot.wasAlreadyOpen,
                              announcingFocus: !snapshot.wasAlreadyOpen)
    }

    private static func handleDragEnded(_ s: inout State) -> [Effect] {
        if let effects = dropDrawerAcrossDisplays(&s) { return effects }
        if let effects = dropAcrossDisplays(&s) { return effects }
        // Adopted first, so the re-place lands the window where the user drew it.
        adoptDraggedSize(&s)
        s.drag = .idle
        return reassertTruthPlane(&s)
    }

    private static func handleFocusChanged(_ s: inout State, _ id: WindowId?,
                                           _ origin: FocusOrigin) -> [Effect] {
        // Emits no `focus`: emira didn't move it, or this is the echo of its own.
        guard let id else {
            s.world.setFocus(nil)              // focus left every managed window
            return []
        }
        if let refusal = refuseSystemFocusEvent(s, id, origin) { return refusal }
        // Our own write onto a pin the core doesn't hold focused is the fence's stacking, not focus:
        // folded, it would put the user on the pin for the gate's length.
        if origin == .ours, s.world.isPinned(id), s.world.focusedWindow != id { return [] }
        if let effects = focusIntoDrawer(&s, id) { return effects }
        return revealAcrossWorkspaces(&s, id)
    }

    private static func handleWindowAway(_ s: inout State, _ id: WindowId, hiding: Bool) -> [Effect] {
        let leave: (inout State) -> Void = { s in
            let wasFocused = s.world.focusedWindow == id
            s.world.setMinimized(id, true)
            if wasFocused { s.world.setFocus(nil) }
        }
        if s.world.drawer(holding: id) != nil { return departFromDrawer(&s, id, leave) }
        // ⌘H takes the whole app, which arrives here a window at a time.
        return departFromLayout(&s, id, passingOver: hiding ? s.world.windows[id]?.bundleId : nil, leave)
    }

    private static func handleWindowFullScreen(_ s: inout State, _ id: WindowId, _ on: Bool) -> [Effect] {
        guard on else {
            // Back in the column nothing moved, at the frame its app restores: the pass writes only a
            // window that came back somewhere else.
            guard s.world.fullScreen.contains(id) else { return [] }
            if s.world.drawer(holding: id) != nil {
                return returnToDrawer(&s, id, focusing: false) { $0.world.setFullScreen(id, false) }
            }
            s.world.setFullScreen(id, false)
            return reassertTruthPlane(&s)
        }
        // Not a departure: nothing on the desktop moves, so the pass only records it off the glass.
        guard s.world.windows[id] != nil, !s.world.fullScreen.contains(id) else { return [] }
        s.world.setFullScreen(id, true)
        // Its drawer closes while it's on its own Space, and it keeps focus there.
        if s.openDrawerWindow == id { return closeDrawer(&s, focus: .stays) }
        return reassertTruthPlane(&s)
    }

    private static func reduceCommand(_ s: inout State, _ command: Command) -> [Effect] {
        switch command {
        case .focus(let direction):
            return handleFocus(&s, direction)

        case .centerColumn:
            guard s.layout.kind == .strip, let focused = s.world.focusedWindow else { return [] }
            return scrollReveal(&s, to: focused, center: true)

        case .toggleDrawer(let name):
            return handleToggleDrawer(&s, name)

        case .openDrawer(let name):
            return handleOpenDrawer(&s, name)

        case .closeDrawer:
            return handleCloseDrawer(&s)

        case .moveIntoDrawer(let name):
            return handleMoveIntoDrawer(&s, name)

        case .moveOutOfDrawer:
            return handleMoveOutOfDrawer(&s)

        case .toggleInDrawer(let name):
            return handleToggleInDrawer(&s, name)

        case .closeWindow:
            // Changes nothing until the app answers with `windowDestroyed`: an unsaved document may keep
            // its window.
            guard let focused = s.world.focusedWindow else { return [] }
            return [.closeWindow(focused)]

        case .cycleWidth:
            return handleCycleWidth(&s)

        case .cycleHeight:
            return handleCycleHeight(&s)

        case .grow(let delta):
            return handleResizeColumn(&s, by: delta, sign: +1)

        case .shrink(let delta):
            return handleResizeColumn(&s, by: delta, sign: -1)

        case .fullscreen(let toggle):
            return handleFullscreen(&s, toggle)

        case .setLayout(let kind):
            return handleSetLayout(&s, kind)

        case .float(let toggle):
            return handleFloat(&s, toggle)

        case .pin(let intent):
            return handlePin(&s, intent)

        case .focusPinned:
            return handleFocusPinned(&s)

        case .moveWindow(let direction):
            return handleMoveWindow(&s, direction)

        case .consumeOrExpel(let direction):
            return handleConsumeOrExpel(&s, direction)

        case .focusWorkspace(let ref):
            return handleFocusWorkspace(&s, ref)

        case .moveToWorkspace(let ref):
            return handleMoveToWorkspace(&s, ref, follow: false)

        case .moveToWorkspaceAndFocus(let ref):
            return handleMoveToWorkspace(&s, ref, follow: true)

        case .focusMonitor(let ref):
            return handleFocusMonitor(&s, ref)

        case .moveToMonitor(let ref):
            return handleMoveToMonitor(&s, ref, follow: false)

        case .moveToMonitorAndFocus(let ref):
            return handleMoveToMonitor(&s, ref, follow: true)

        case .moveWorkspaceToMonitor(let ref):
            return handleMoveWorkspaceToMonitor(&s, ref, follow: false)

        case .moveWorkspaceToMonitorAndFocus(let ref):
            return handleMoveWorkspaceToMonitor(&s, ref, follow: true)

        case .exec(let line):
            return [.exec(line)]

        case .override(let intent):
            return [.override(intent)]

        case .debug(.move(let selector, .workspace(let destination))):
            return handleDebugMove(&s, selector, to: destination)

        case .debug(.move(let selector, .drawer(let name))):
            return debugMoveToDrawer(&s, selector, name)

        // Reads, answered by the shell off `Runtime.state`.
        case .debug(.state), .watch:
            return []
        }
    }

    private static func handleFocus(_ s: inout State, _ direction: Direction) -> [Effect] {
        // A drawer has no neighbours: leaving it is a verb of its own.
        if let focused = s.world.focusedWindow,
           s.world.drawer(holding: focused) != nil || s.belongsToOpenDrawer(focused) { return [] }

        // A pin has the layout one way and the display's edge the other. Ahead of the re-entry below,
        // which would read `left` off a left pin as entering at the far end.
        if let focused = s.world.focusedWindow, let pin = s.world.pins[focused] {
            guard direction == pin.side.towardsStrip else { return [] }
            return enterLayout(&s, from: pin.side)
        }

        guard s.layout.kind == .strip else { return focusAlongDiagonal(&s, direction) }

        // Untiled: re-enter at the end the direction came from, so `right` lands leftmost.
        let column = s.world.focusedWindow.flatMap { s.layout.columnIndex(ofWindow: $0) }
        guard let column else {
            let entry = direction == .left
                ? s.layout.columns.last?.windowIds.first
                : s.layout.columns.first?.windowIds.first
            guard let entry else { return [] }
            s.world.setFocus(entry)
            return scrollReveal(&s, to: entry, center: s.config.centerFocusedColumn) + [.focus(entry)]
        }

        switch direction.axis {
        case .horizontal:
            let targetColumn = direction == .right ? column + 1 : column - 1
            guard s.layout.columns.indices.contains(targetColumn),
                  let target = s.layout.columns[targetColumn].windowIds.first else {
                return focusPin(&s, on: direction == .left ? .left : .right)
            }
            s.world.setFocus(target)
            return scrollReveal(&s, to: target, center: s.config.centerFocusedColumn) + [.focus(target)]

        case .vertical:
            guard let current = s.world.focusedWindow else { return [] }
            let stack = s.layout.columns[column].windowIds
            guard let row = stack.firstIndex(of: current) else { return [] }
            let targetRow = direction == .down ? row + 1 : row - 1
            guard stack.indices.contains(targetRow) else { return [] }
            let target = stack[targetRow]
            s.world.setFocus(target)
            return [.focus(target), .raise(target)]   // within a column: no scroll, so no cover
        }
    }

    /// One slot along the stored order, never a promotion, so `focus left` twice can't oscillate
    /// between two windows. The raise brings a buried tile back into view.
    private static func focusAlongDiagonal(_ s: inout State, _ direction: Direction) -> [Effect] {
        let slots = s.layout.allWindowIds
        guard !slots.isEmpty else { return [] }
        let backwards = direction == .left || direction == .up
        guard let here = s.world.focusedWindow.flatMap({ slots.firstIndex(of: $0) }) else {
            let entry = backwards ? slots[slots.count - 1] : slots[0]
            s.world.setFocus(entry)
            return [.focus(entry), .raise(entry)]
        }
        let next = backwards ? here - 1 : here + 1
        guard slots.indices.contains(next) else {
            // Past either end the row carries on into a pin; the vertical axis has none.
            guard direction.axis == .horizontal else { return [] }
            return focusPin(&s, on: direction == .left ? .left : .right)
        }
        let target = slots[next]
        s.world.setFocus(target)
        return [.focus(target), .raise(target)]
    }

    private static func focusPin(_ s: inout State, on side: PinSide) -> [Effect] {
        guard let monitor = s.monitors.focused, let target = s.world.pinned(on: monitor, side),
              target != s.world.focusedWindow else { return [] }
        s.world.setFocus(target)
        return [.focus(target), .raise(target)]
    }

    /// Shared by `enterLayout` and `restingOffset`: if they disagreed, coming back from a pin would
    /// scroll.
    private static func layoutReentry(_ s: State, on strip: Layout, from side: PinSide) -> WindowId? {
        let anchor = [s.world.focusedWindow, s.world.lastTiledFocus].compactMap { $0 }
            .first { strip.columnIndex(ofWindow: $0) != nil }
        return anchor ?? (side == .left ? strip.columns.first : strip.columns.last)?.windowIds.first
    }

    private static func enterLayout(_ s: inout State, from side: PinSide) -> [Effect] {
        guard let entry = layoutReentry(s, on: s.layout, from: side) else { return [] }
        s.world.setFocus(entry)
        return scrollReveal(&s, to: entry, center: s.config.centerFocusedColumn) + [.focus(entry)]
    }

    /// Left pin, right pin, layout, skipping empty sides.
    private static func handleFocusPinned(_ s: inout State) -> [Effect] {
        guard let monitor = s.monitors.focused else { return [] }
        let held = PinSide.allCases.filter { s.world.pinned(on: monitor, $0) != nil }
        guard let first = held.first else { return [] }
        guard let here = s.world.focusedWindow.flatMap({ id in
            held.firstIndex { s.world.pinned(on: monitor, $0) == id }
        }) else { return focusPin(&s, on: first) }
        guard here + 1 < held.count else { return enterLayout(&s, from: held[here]) }
        return focusPin(&s, on: held[here + 1])
    }

    // Pinning

    private static func handleSetLayout(_ s: inout State, _ kind: Layout.Kind) -> [Effect] {
        let shown = s.monitors.shown
        guard s.workspaces[shown].kind != kind else { return [] }
        let old = actingSnapshot(s)

        var layout = s.workspaces[shown]
        layout.setKind(kind)
        s.workspaces[shown] = layout
        // It declines on a cascade, so one call serves both directions.
        s.applySoloFullscreen(on: shown)

        // No `mover`: nothing is being carried past anything. Every tile is travelling.
        return finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                    focused: s.world.focusedWindow, mover: nil, animatingFrom: old)
    }

    /// `off` with focus on the strip releases what the display holds, so a pin can be let go without
    /// visiting it first.
    private static func handlePin(_ s: inout State, _ intent: PinIntent) -> [Effect] {
        guard let (monitor, metrics) = s.acting(), let focused = s.world.focusedWindow,
              s.world.windows[focused] != nil else { return [] }

        guard let side = intent.side else {
            let releasing = s.world.isPinned(focused) ? [focused]
                : PinSide.allCases.compactMap { s.world.pinned(on: monitor, $0) }
            return releasing.flatMap { unpinWindow(&s, $0) }
        }

        let held = s.world.pins[focused]
        if held?.monitor == monitor, held?.side == side {
            return intent.toggles ? unpinWindow(&s, focused) : []
        }
        // Pin to pin: nothing joins or leaves the strip, but every column feels the clear area move.
        if let held {
            let old = actingSnapshot(s)
            s.world.setPin(focused, on: monitor, side: side, widthPreset: held.widthPreset,
                           widthOverride: held.widthOverride)
            guard !old.isEmpty else { return reassertTruthPlane(&s) }
            return finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                        focused: focused, mover: focused, animatingFrom: old)
        }

        // The band takes the column's width, both rungs, so the width verbs drive it. A fullscreen
        // column lends its resolved width, unsqueezed, and not the flag.
        let column = s.layout.columnIndex(ofWindow: focused).map { s.layout.columns[$0] }
        let lent = column.map { column in
            metrics.unsqueezed(s.layout.resolvedWidth(of: column, metrics: metrics),
                               keeping: s.layout.nominalWidth(of: column, metrics: metrics))
        }
        return departFromLayout(&s, focused) { s in
            s.world.setPin(focused, on: monitor, side: side, widthPreset: column?.widthPreset ?? 0,
                           widthOverride: lent.flatMap { metrics.widthExtent.proportion(of: $0) })
        }
    }

    /// Focus isn't announced: it's already here or belongs elsewhere, and re-asserting it can make an
    /// app raise a different window.
    private static func unpinWindow(_ s: inout State, _ id: WindowId) -> [Effect] {
        guard let metrics = s.metrics(), let pin = s.world.pins[id] else { return [] }
        let width = pin.widthOverride ?? metrics.widthPresets.size(at: pin.widthPreset)
        let before = strandedGeometry(&s)
        let beside = tiledAnchor(s)
        s.world.clearPin(id)
        guard s.world.participatesInTiling(id), !before.isEmpty else { return reassertTruthPlane(&s) }
        return arriveOnLayout(&s, id, beside: beside, old: before, width: width,
                             announcingFocus: false)
    }

    /// A structural edit rather than a column resize: a band changing width moves every column at once,
    /// with no single width to spring. `LayoutMetrics.pinWidth` clamps.
    private static func resizePin(
        _ s: inout State, _ id: WindowId,
        _ retarget: (PinPlacement, LayoutMetrics, Double) -> (preset: Int, override: PresetSize?)
    ) -> [Effect] {
        guard let (monitor, metrics) = s.acting(), let pin = s.world.pins[id], pin.monitor == monitor,
              let from = metrics.pinWidth(pin.side) else { return [] }
        let old = actingSnapshot(s)
        let intent = retarget(pin, metrics, from)
        s.world.setPinWidth(id, preset: intent.preset, override: intent.override)
        // A cycle landing on the same width moves nothing but still stores the rung, so the next press
        // acts at once.
        guard let after = s.metrics(of: monitor)?.pinWidth(pin.side),
              !approximatelyEqualScalar(from, after), !old.isEmpty else {
            return reassertTruthPlane(&s)
        }
        return finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                    focused: s.world.focusedWindow, mover: id, animatingFrom: old)
    }

    // Structural edits

    /// `widths` serves both `naturalFrames` reads, so an in-flight resize cancels out of the difference.
    struct StructuralSnapshot {
        let monitor: MonitorId
        /// What a pinch fades out.
        let shown: WorkspaceName
        let widths: [ColumnId: Double]
        /// Every window on every workspace this display holds. The offset they were read at isn't kept.
        let frames: [WindowId: Rect]
        /// What was on screen: half of the two-geometry scope.
        let departing: [WindowId]

        /// `frame` is where its app opened it, which is also where the cover filmed it, so the raise
        /// doesn't pop.
        func including(_ id: WindowId, at frame: Rect) -> StructuralSnapshot {
            var frames = self.frames
            frames[id] = frame
            return StructuralSnapshot(monitor: monitor, shown: shown, widths: widths, frames: frames,
                                      departing: departing)
        }
    }

    /// Taken after `reconcile` and the handler's guards, or the reconcile's own churn would read as
    /// displacement. Both screens read `travelling`, an address about to change displays, as their own,
    /// so the destination's switch slides it in from one screen away.
    private static func structuralSnapshot(_ s: State, on monitor: MonitorId,
                                           travelling: WorkspaceName? = nil) -> StructuralSnapshot? {
        guard let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return nil }
        let start = s.motion.offset(of: monitor).current
        let widths = s.motion.currentColumnWidths
        var drawn = s.monitors.owned(of: monitor)
        if let travelling, !drawn.contains(travelling) { drawn.append(travelling) }
        // Pins are on no strip, so they're merged in to give a moving pin a before. They stay out of
        // `departing`: a still pin belongs in the base, behind the cut, not in the cover.
        var frames = s.workspaces.naturalFrames(shown: shown, among: drawn,
                                                scrollOffset: start, metrics: metrics, widths: widths)
        for pin in metrics.pinFrames { frames[pin.window] = pin.frame }
        return StructuralSnapshot(
            monitor: monitor,
            shown: shown,
            widths: widths,
            frames: frames,
            departing: s.workspaces[shown].visibleWindowIds(scrollOffset: start, metrics: metrics))
    }

    /// Deduplicated, so one display is the special case of several. Empty, with no display attached,
    /// is the snap signal.
    static func snapshots(_ s: State, of monitors: [MonitorId?],
                                  travelling: WorkspaceName? = nil) -> [StructuralSnapshot] {
        var seen: Set<MonitorId> = []
        return monitors.compactMap { $0 }.filter { seen.insert($0).inserted }
            .compactMap { structuralSnapshot(s, on: $0, travelling: travelling) }
    }

    private static func actingSnapshot(_ s: State) -> [StructuralSnapshot] {
        snapshots(s, of: [s.monitors.focused])
    }

    /// A window handed across displays is missing from the after side on the display it left and from
    /// the before side on the one it reached, so neither display's own difference sees it travel.
    private struct Crossing {
        let window: WindowId
        let to: MonitorId
        let was: Rect
        let now: Rect
    }

    private static func crossing(_ s: State, _ id: WindowId, leaving snapshots: [StructuralSnapshot],
                                 widths: [ColumnId: Double]) -> Crossing? {
        guard let source = snapshots.first(where: { $0.frames[id] != nil }), let was = source.frames[id],
              let home = s.workspaces.workspace(of: id),
              let owner = s.monitors.monitor(of: home), owner != source.monitor,
              let now = naturalFrame(s, of: id, on: owner, widths: widths) else { return nil }
        return Crossing(window: id, to: owner, was: was, now: now)
    }

    /// Where `monitor`'s cover draws `id`, in global coordinates, so two covers agree about a window in
    /// flight between them.
    static func naturalFrame(_ s: State, of id: WindowId, on monitor: MonitorId,
                                     widths: [ColumnId: Double]) -> Rect? {
        guard let home = s.workspaces.workspace(of: id), let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return nil }
        return s.workspaces.naturalFrames(shown: shown, among: [home],
                                          scrollOffset: s.motion.offset(of: monitor).current,
                                          metrics: metrics, widths: widths)[id]
    }

    /// No `.focus`: focus already sits on the mover, and a redundant AX set can make an app raise.
    private static func handleMoveWindow(_ s: inout State, _ direction: Direction) -> [Effect] {
        guard s.metrics() != nil,
              let focused = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: focused) else { return [] }

        let old = actingSnapshot(s)

        // A copy: never re-read after the mutation, and passing `s.layout.columns[…]` into a mutating
        // call on `s.layout` would overlap access.
        let column = s.layout.columns[index]
        let edit: LayoutEdit
        // On a cascade every direction takes the horizontal arm, which for its singleton columns swaps
        // neighbouring slots.
        let cascade = s.layout.kind == .stack
        let forward = direction == .right || direction == .down
        switch cascade ? .horizontal : direction.axis {
        case .horizontal:
            edit = column.windowIds.count == 1
                ? s.layout.moveColumn(column.id, to: forward ? index + 1 : index - 1)
                : s.workspaces.extract(window: focused, toNewColumnAt: forward ? index + 1 : index)
        case .vertical:
            guard let row = column.windowIds.firstIndex(of: focused) else { return [] }
            edit = s.layout.moveWindowWithinColumn(focused, to: direction == .down ? row + 1 : row - 1)
        }
        // On a cascade only a tile going forward is drawn on top: one going back heads for a slot behind
        // its neighbour, and elevated it would pop at the cross-fade.
        let mover = cascade && !forward ? nil : focused
        return finishStructuralEdit(&s, edit, focused: focused, mover: mover, animatingFrom: old)
    }

    /// `down` pulls the next column's top window into this one and `up` pushes the focused window out
    /// right, so the switch is over `direction`, not its axis. At the strip's end an expel still makes
    /// its column.
    private static func handleConsumeOrExpel(_ s: inout State, _ direction: Direction) -> [Effect] {
        guard s.layout.kind == .strip else { return [] }
        guard s.metrics() != nil,
              let focused = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: focused) else { return [] }

        let old = actingSnapshot(s)

        let column = s.layout.columns[index]      // a copy; never re-read after the mutation
        let edit: LayoutEdit
        var mover = focused
        switch direction {
        case .left, .right:
            if column.windowIds.count > 1 {
                edit = s.workspaces.extract(window: focused,
                                            toNewColumnAt: direction == .right ? index + 1 : index)
            } else {
                let side = direction == .right ? index + 1 : index - 1
                guard s.layout.columns.indices.contains(side) else { return [] }
                let neighbour = s.layout.columns[side]
                let row = direction == .right ? 0 : neighbour.windowIds.count
                edit = s.layout.move(window: focused, toColumn: neighbour.id, at: row)
            }

        case .down:
            // `count` is the pre-merge stack height.
            guard s.layout.columns.indices.contains(index + 1),
                  let pulled = s.layout.columns[index + 1].windowIds.first else { return [] }
            mover = pulled
            edit = s.layout.move(window: pulled, toColumn: column.id, at: column.windowIds.count)

        case .up:
            edit = s.workspaces.extract(window: focused, toNewColumnAt: index + 1)
        }
        return finishStructuralEdit(&s, edit, focused: focused, mover: mover, animatingFrom: old)
    }

    /// Each display a snapshot names decides for itself whether to open a cover. The scope spans both
    /// geometries, so a column the edit evicts doesn't slide out as a hole. `mover` is drawn on top
    /// (`nil` for a departure); `focused` is framed by the display whose strip holds it (`nil` keeps the
    /// offset); no snapshots snaps; `framedAt` is a resting offset to use instead of framing `focused`;
    /// `leavingDrawer` travels under the drawer style while the strip making room for it travels under
    /// the window style.
    static func finishStructuralEdit(_ s: inout State, _ edit: LayoutEdit,
                                             focused: WindowId?, mover: WindowId?,
                                             animatingFrom snapshots: [StructuralSnapshot],
                                             travelling: WindowId? = nil,
                                             leavingDrawer: WindowId? = nil,
                                             framedAt: Double? = nil) -> [Effect] {
        guard edit.moved else { return [] }
        if let dead = edit.destroyedColumn { s.motion.removeColumnWidthAnimator(dead) }

        guard !snapshots.isEmpty else {          // not animating this one — land it at once
            if let monitor = s.monitors.focused,
               let end = restingOffset(s, on: monitor, focused: focused, framedAt: framedAt) {
                s.motion.snapViewport(to: end, on: monitor)
            }
            return reassertTruthPlane(&s)
        }

        // Against one snapshot's widths, so an in-flight resize cancels out. Seeded once: both covers
        // read this one displacement.
        let crossed = travelling.flatMap {
            crossing(s, $0, leaving: snapshots, widths: snapshots[0].widths)
        }
        if let crossed, animates(s, crossed.window == leavingDrawer ? .drawer : .window) {
            s.motion.displaceWindow(crossed.window, by: crossed.was.delta(from: crossed.now),
                                    params: s.config.spring, on: crossed.to)
        }

        var effects: [Effect] = []
        var snapped = false
        for old in snapshots {
            let monitor = old.monitor
            // Metrics are re-read rather than carried in the snapshot: `cycle-height` forgets a
            // column's corrections between the two, and the new geometry is the corrected one.
            guard let metrics = s.metrics(of: monitor), let shown = s.monitors.shown(on: monitor),
                  let end = restingOffset(s, on: monitor, focused: focused, framedAt: framedAt)
            else { continue }
            let strip = s.workspaces[shown]
            // Re-read: a switch snaps the offset to the incoming strip's remembered scroll in between,
            // which cancels the horizontal axis out of the seed.
            let start = s.motion.offset(of: monitor).current

            // A pin is scoped only when its own frame moves: filmed standing still, the one live window
            // on the screen would freeze.
            let movingPins = metrics.pinFrames.filter { pin in
                old.frames[pin.window].map { !approximatelyEqual($0, pin.frame) } ?? true
            }
            let scope = scopeUnion(s, old.departing,
                                   strip.sweptWindowIds(from: start, to: end, metrics: metrics),
                                   drawnBy: monitor, carrying: crossed?.window,
                                   including: movingPins.map(\.window))

            guard s.motion.isTransitioning(on: monitor)
                    || (s.config.coverMode.covers && !scope.isEmpty) else {
                s.motion.snapViewport(to: end, on: monitor)
                snapped = true
                continue
            }

            // The same offset and widths. A window that changed displays appears on one side only and is
            // skipped below.
            var new = s.workspaces.naturalFrames(shown: shown, among: s.monitors.owned(of: monitor),
                                                 scrollOffset: start, metrics: metrics,
                                                 widths: old.widths)
            for pin in metrics.pinFrames { new[pin.window] = pin.frame }
            // Scoped only: a window with no layer has nothing to lag behind. The crossing was seeded
            // above, once for both displays.
            let moves: [(id: WindowId, delta: Rect)] = scope.compactMap { id in
                guard id != crossed?.window, let was = old.frames[id], let now = new[id],
                      !approximatelyEqual(was, now) else { return nil }
                return (id, was.delta(from: now))
            }
            // A window carried from the leaving workspace onto the arriving one travels as itself: its
            // displacement is already only its change of place, and the workspaces pass it either side.
            let switching = old.shown != shown
            let pinching = switching && pinches(s, .workspace)
            let movers = Set(old.departing.filter { s.workspaces.workspace(of: $0) == shown })
            for move in moves {
                let trip: Trip = move.id == leavingDrawer ? .drawer
                    : switching && !movers.contains(move.id) && s.workspaces.workspace(of: move.id) != nil
                        ? .workspace : .window
                // A pinch's workspaces dissolve where they stand.
                guard animates(s, trip), !(trip == .workspace && pinching) else { continue }
                s.motion.displaceWindow(move.id, by: move.delta, params: s.config.spring, on: monitor)
            }
            if switching, !pinching { s.motion.endDissolve(on: monitor) }

            // The viewport is asked separately because closing the strip's last column displaces nobody,
            // the crossing because it isn't in `moves`, and the pins because pinning a strip's only
            // window leaves nothing behind to displace.
            let carries = crossed.map { scope.contains($0.window) } ?? false
            let scrolls = !approximatelyEqualScalar(end, start)
            guard !moves.isEmpty || !movingPins.isEmpty || carries || scrolls
                    || s.motion.isTransitioning(on: monitor) else {
                s.motion.snapViewport(to: end, on: monitor)
                snapped = true
                continue
            }

            effects += driveTransition(&s, on: monitor, to: end, scope: scope)
            if pinching {
                s.motion.beginPinch(from: old.shown, to: shown, movers: movers,
                                    width: metrics.workingArea.width, settings: s.config.workspacePinch,
                                    on: monitor)
            }
            // After `driveTransition`, which is where the session is born.
            if let mover { s.motion.elevate(mover, on: monitor) }
            // The display it left can't place it from its own strips; marking both costs nothing.
            if carries, let crossed { s.motion.carry(crossed.window, on: monitor) }
            // Emits nothing for a session still capturing, nor for a mover just pulled into scope.
            effects += elevationEffects(s, on: monitor)
            // Ticks skip a settled display, and an edit can change what a raised cover draws without
            // animating anything. Last, so it reads the elevation and the carry.
            effects += emitLayerFrames(s, on: monitor)
        }
        // A display that opened a cover is held back by its gate and teleports at `coverOnScreen`.
        return snapped ? effects + reassertTruthPlane(&s) : effects
    }

    /// `framedAt` is the acting display's alone: only one display can be restoring a viewport the verb
    /// remembered.
    private static func restingOffset(_ s: State, on monitor: MonitorId, focused: WindowId?,
                                      framedAt: Double?) -> Double? {
        guard let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return nil }
        let strip = s.workspaces[shown]
        let start = s.motion.offset(of: monitor).current
        // A focused pin frames the place `focus-pinned` returns to, so coming back doesn't scroll. A
        // float frames nothing: re-framing would slide the strip under a window standing still.
        let subject = focused.flatMap { strip.columnIndex(ofWindow: $0) != nil ? $0 : nil }
            ?? focused.flatMap { s.world.pins[$0]?.side }
                .flatMap { layoutReentry(s, on: strip, from: $0) }
        let revealed = subject.flatMap {
            s.config.centerFocusedColumn
                ? strip.scrollOffsetToCenter(window: $0, metrics: metrics)
                : strip.scrollOffsetToReveal(window: $0, from: start, metrics: metrics)
        }
        guard monitor != s.monitors.focused else { return framedAt ?? revealed ?? start }
        // Framing nothing, another display stays put, but inside its strip, which the edit may have
        // shrunk.
        return revealed ?? (s.config.centerFocusedColumn
            ? start : strip.clampScrollOffset(start, metrics: metrics))
    }

    /// Bottom to top: a dissolve's arriving workspace over the leaving one, then the elevated window,
    /// then any drawer, which stands over everything. Appended wherever the order can change.
    private static func elevationEffects(_ s: State, on monitor: MonitorId) -> [Effect] {
        guard let session = s.motion.transition(of: monitor) else { return [] }
        let top = session.elevatedLayer
        var layers: [LayerId] = []
        if let dissolve = session.dissolve {
            layers = session.bindings.filter {
                s.workspaces.workspace(of: $0.window) == dissolve.arriving && $0.layer != top
            }.map(\.layer)
        }
        if let top { layers.append(top) }
        let drawers = session.bindings.filter { s.world.drawer(holding: $0.window) != nil }
        layers += drawers.map(\.layer)
        // Unless focus has left one for a window the glass already shows over it.
        if let drawer = drawers.last, let over = drawnOver(s, drawer.window, on: monitor),
           let layer = session.layerId(for: over) {
            layers.append(layer)
        }
        return layers.map(Effect.elevateLayer)
    }

    // Workspaces

    private static func handleFocusWorkspace(_ s: inout State, _ ref: WorkspaceRef) -> [Effect] {
        let destination = s.resolve(ref)
        guard destination != s.monitors.shown else {
            // A drawer is on no workspace, so the one under it is still somewhere to go.
            guard let open = s.openDrawer, open.monitor == s.monitors.focused else { return [] }
            return closeDrawer(&s, focus: .strip)
        }
        return switchWorkspace(&s, to: destination, animatingFrom: snapshots(s, of: [host(s, destination)]))
    }

    /// Focus lands on the address's remembered window or on nothing: an empty display can hold focus,
    /// and the next window opens there.
    private static func handleFocusMonitor(_ s: inout State, _ ref: MonitorRef) -> [Effect] {
        guard let target = s.resolve(ref), target != s.monitors.focused,
              let destination = s.monitors.shown(on: target) else { return [] }
        return switchWorkspace(&s, to: destination, animatingFrom: snapshots(s, of: [target]))
    }

    /// A window, not its column. It opens beside the destination's remembered focus and becomes it, so a
    /// run of moves builds a group.
    private static func handleMoveToWorkspace(_ s: inout State, _ ref: WorkspaceRef,
                                              follow: Bool) -> [Effect] {
        if let focused = s.world.focusedWindow, s.world.drawer(holding: focused) != nil {
            return moveDrawerWindow(&s, focused, to: s.resolve(ref), follow: follow)
        }
        return moveToWorkspace(&s, s.resolve(ref), follow: follow)
    }

    /// As launch places a window a rule sends elsewhere: no cover and no switch. Focus stays unless its
    /// window leaves the strip in view.
    private static func handleDebugMove(_ s: inout State, _ selector: WindowSelector,
                                        to destination: WorkspaceName) -> [Effect] {
        // Strip order across the workspaces, so an app's windows keep their order where they land.
        let moving = s.workspaces.allWindowIds.filter { id in
            guard s.workspaces.workspace(of: id) != destination else { return false }
            switch selector {
            case .id(let wanted): return id == wanted
            case .app(let bundle): return s.world.windows[id]?.bundleId == bundle
            }
        }
        guard !moving.isEmpty else { return [] }

        let focused = s.world.focusedWindow
        let leaving = focused.map(moving.contains) == true && destination != s.monitors.shown
        let index = focused.flatMap { s.layout.columnIndex(ofWindow: $0) }
        let heir = leaving
            ? successor(s.layout, column: index.map { s.layout.columns[$0].id }, at: index, recent: nil,
                        anchor: tiledAnchor(s), passingOver: Set(moving))
            : focused

        var sources: Set<WorkspaceName> = []
        var anchor = s.workspaces[lastFocusOf: destination]
        for id in moving {
            if let source = s.workspaces.workspace(of: id) { sources.insert(source) }
            let edit = s.move(window: id, to: destination, insertingAfter: anchor)
            if let dead = edit.destroyedColumn { s.motion.removeColumnWidthAnimator(dead) }
            anchor = id
        }
        for source in sources { s.applySoloFullscreen(on: source) }
        s.applySoloFullscreen(on: destination)

        if leaving { s.world.setFocus(heir) }
        // No snapshot is the snap: the viewport comes to rest on whatever holds focus, at once.
        let effects = finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                           focused: heir, mover: nil, animatingFrom: [])
        guard leaving, let heir else { return effects }
        return effects + [.focus(heir)]
    }

    private static func handleMoveToMonitor(_ s: inout State, _ ref: MonitorRef,
                                            follow: Bool) -> [Effect] {
        // An open drawer goes with its window, and stays a drawer.
        if let focused = s.world.focusedWindow, focused == s.openDrawerWindow {
            return moveDrawerToMonitor(&s, ref)
        }
        guard let target = s.resolve(ref), target != s.monitors.focused,
              let destination = s.monitors.shown(on: target) else { return [] }
        return moveToWorkspace(&s, destination, follow: follow)
    }

    private static func moveToWorkspace(_ s: inout State, _ destination: WorkspaceName,
                                        follow: Bool, droppedAt dropped: Rect? = nil) -> [Effect] {
        guard destination != s.monitors.shown,
              let moved = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: moved) else { return [] }

        // The destination's owner is read before `State.move` assigns one, or every move would look like
        // a same-display one.
        let old = snapshots(s, of: [s.monitors.focused, s.monitors.monitor(of: destination)]).map {
            // A window a hand put down travels from there, which is also where the cover films it.
            guard let dropped, $0.frames[moved] != nil else { return $0 }
            return $0.including(moved, at: dropped)
        }
        let column = s.layout.columns[index].id
        let edit = s.move(window: moved, to: destination,
                          insertingAfter: s.workspaces[lastFocusOf: destination])
        guard edit.moved else { return [] }
        if let dead = edit.destroyedColumn { s.motion.removeColumnWidthAnimator(dead) }
        s.workspaces[lastFocusOf: destination] = moved
        // Both ends: the source may be down to its last window and the destination up off its first.
        s.applySoloFullscreen(on: s.monitors.shown, destination)

        if follow {
            return switchWorkspace(&s, to: destination, focusing: moved, mover: moved,
                                   animatingFrom: old, travelling: moved)
        }

        // `recent: nil`: until the placement pass below runs, the newest window on screen is the one just
        // sent away.
        let heir = successor(s.layout, column: column, at: index, recent: nil, anchor: tiledAnchor(s))
        s.world.setFocus(heir)
        let effects = finishStructuralEdit(&s, edit, focused: heir, mover: moved, animatingFrom: old,
                                           travelling: moved)
        return heir.map { effects + [.focus($0)] } ?? effects
    }

    /// No window changes strips: the address travels, and each screen runs its own workspace switch.
    private static func handleMoveWorkspaceToMonitor(_ s: inout State, _ ref: MonitorRef,
                                                     follow: Bool) -> [Effect] {
        guard let source = s.monitors.focused, let target = s.resolve(ref),
              target != source else { return [] }
        let travelling = s.monitors.shown

        // Banked before the snapshot, which places the arriving address at its remembered scroll: later,
        // the difference would add a sideways term to a vertical slide.
        s.workspaces[scrollOffsetOf: travelling] = s.motion.offset(of: source).current
        s.workspaces[lastFocusOf: travelling] = s.world.focusedWindow.flatMap {
            s.workspaces[travelling].columnIndex(ofWindow: $0) == nil ? nil : $0
        }
        let old = snapshots(s, of: [source, target], travelling: travelling)
        s.show(travelling, on: target)

        if let landed = s.monitors.shown(on: source) {
            s.motion.snapViewport(to: s.workspaces[scrollOffsetOf: landed], on: source)
        }
        s.motion.snapViewport(to: s.workspaces[scrollOffsetOf: travelling], on: target)

        if follow { s.monitors.focus(target) }
        // Focus follows the screen the user is on, not the workspace.
        let landing = s.monitors.shown
        let wanted = s.workspaces[lastFocusOf: landing] ?? s.workspaces[landing].allWindowIds.first
        s.world.setFocus(wanted)
        if let wanted { s.workspaces[lastFocusOf: landing] = wanted }

        var effects = finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                           focused: wanted, mover: nil, animatingFrom: old)
        if let wanted { effects.append(.focus(wanted)) }
        return effects
    }

    private static func host(_ s: State, _ destination: WorkspaceName) -> MonitorId? {
        s.monitors.monitor(of: destination) ?? s.monitors.focused
    }

    private static func isCascade(_ s: State, holding id: WindowId) -> Bool {
        s.workspaces.workspace(of: id).map { s.workspaces[$0].kind == .stack } ?? false
    }

    /// A window on no workspace is held by the acting display.
    private static func host(_ s: State, holding id: WindowId) -> MonitorId? {
        if let pin = s.world.pins[id] { return pin.monitor }
        if let open = s.openDrawer, s.world.drawers[open.name] == id { return open.monitor }
        guard let name = s.workspaces.workspace(of: id) else { return s.monitors.focused }
        return host(s, name)
    }

    /// An address another display holds is reached by going there: the user moves first, that display
    /// switches, and the one left keeps what it shows. `announcingFocus` is false where the shell already
    /// moved focus.
    static func switchWorkspace(_ s: inout State, to destination: WorkspaceName,
                                        focusing wanted: WindowId? = nil,
                                        mover: WindowId? = nil,
                                        animatingFrom old: [StructuralSnapshot],
                                        travelling: WindowId? = nil,
                                        leavingDrawer: WindowId? = nil,
                                        announcingFocus: Bool = true) -> [Effect] {
        // Remembered here, not with the outgoing scroll below: on a cross-display switch the address the
        // user leaves isn't the one going off screen. A float has no column to return to.
        let here = s.monitors.shown
        s.workspaces[lastFocusOf: here] = s.world.focusedWindow.flatMap {
            s.workspaces[here].columnIndex(ofWindow: $0) == nil ? nil : $0
        }
        // The user moves first, so every read below is the switching display's own.
        if let owner = s.monitors.monitor(of: destination) { s.monitors.focus(owner) }

        // After the move, so it's asked of the display about to change: an unanimated switch mustn't
        // leave a cover over a desktop it no longer pictures.
        var effects = old.isEmpty ? abandonTransition(&s) : []

        let outgoing = s.monitors.shown
        s.workspaces[scrollOffsetOf: outgoing] = s.viewport.offset.current

        s.show(destination)
        s.motion.snapViewport(to: s.workspaces[scrollOffsetOf: destination], on: s.monitors.focused)

        // An empty workspace focuses nothing, written rather than skipped: left on the old strip, focus
        // would aim every verb at a window the user can't see.
        let target = wanted ?? s.workspaces[lastFocusOf: destination] ?? s.layout.allWindowIds.first
        s.world.setFocus(target)
        if let target { s.workspaces[lastFocusOf: destination] = target }

        effects += finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                        focused: target, mover: mover, animatingFrom: old,
                                        travelling: travelling, leavingDrawer: leavingDrawer)
        if let target, announcingFocus { effects.append(.focus(target)) }
        return effects
    }

    // The focus we did not ask for (`[focus] system-events`)

    /// `nil` admits. With nothing to restore to, the refusal is `.focusNothing`: admitting would switch
    /// the desktop to a workspace nobody asked for.
    private static func refuseSystemFocusEvent(_ s: State, _ id: WindowId,
                                               _ origin: FocusOrigin) -> [Effect]? {
        // `metrics` witnesses that a placement has ever run; before that there's nothing to judge a
        // report against.
        guard origin == .system, s.config.systemFocusEvents != .respect,
              s.metrics() != nil else { return nil }
        guard !admitsSystemFocusEvent(s, id) else { return nil }
        // Focus first: a float has no column, so `tiledAnchor` declines it, but it's what the user was
        // looking at.
        guard let restore = s.world.focusedWindow ?? tiledAnchor(s) else {
            return s.monitors.focused.map { [.focusNothing($0)] } ?? []
        }
        // Already ours: admitted, and the reveal keeps the promise that focus is on something visible.
        guard restore != id else { return nil }
        return [.restoreFocus(restore)]
    }

    private static func admitsSystemFocusEvent(_ s: State, _ id: WindowId) -> Bool {
        switch s.config.systemFocusEvents {
        case .respect:
            return true
        case .onScreen:
            return s.world.isOnScreen(id)
        case .ignore:
            return s.world.isOnScreen(id) && !s.world.participatesInTiling(id)
        }
    }

    private static func handlePointerEntered(_ s: inout State, _ id: WindowId) -> [Effect] {
        guard s.config.focusFollowsPointer, s.world.focusedWindow != id,
              s.world.windows[id] != nil else { return [] }
        // An open drawer owns focus on its display: the strip under it is veiled, not hovered.
        if let open = s.openDrawer, s.display(showing: id) == open.monitor { return [] }
        // On a cascade hovering would thrash focus across the overlapping tiles.
        guard !isCascade(s, holding: id) else { return [] }
        // Only onto a display already showing the window's strip: the pointer had to get there.
        if let home = s.workspaces.workspace(of: id), let owner = s.monitors.monitor(of: home),
           s.monitors.shown(on: owner) == home {
            s.monitors.focus(owner)
        }
        s.world.setFocus(id)
        guard s.layout.columnIndex(ofWindow: id) != nil else { return [.focus(id)] }
        return scrollReveal(&s, to: id, center: s.config.centerFocusedColumn) + [.focus(id)]
    }

    /// `nil` when the focused window's strip is on screen, which leaves `reveal`'s snap as the whole
    /// response.
    private static func revealAcrossDisplays(_ s: inout State, _ focused: WindowId) -> [Effect]? {
        // With nothing attached, `Monitors` alone knows what the desktop shows, and a switch would
        // overwrite it.
        guard !s.monitors.ids.isEmpty else { return nil }
        guard let home = s.workspaces.workspace(of: focused),
              !s.monitors.shownWorkspaces.contains(home) else { return nil }
        return switchWorkspace(&s, to: home, focusing: focused, animatingFrom: [],
                               announcingFocus: false)
    }

    /// Focus is recorded inside the switch, which remembers the outgoing workspace's focus: set first,
    /// it would read `nil` and wipe that. No `.focus` goes out, so a feedback loop can't be represented.
    private static func revealAcrossWorkspaces(_ s: inout State, _ id: WindowId) -> [Effect] {
        if let home = s.workspaces.workspace(of: id), home != s.monitors.shown {
            return switchWorkspace(&s, to: home, focusing: id,
                                   animatingFrom: snapshots(s, of: [host(s, home)]),
                                   announcingFocus: false)
        }
        s.world.setFocus(id)
        guard s.layout.columnIndex(ofWindow: id) != nil else {
            return reveal(&s, id, center: s.config.centerFocusedColumn)
        }
        return scrollReveal(&s, to: id, center: s.config.centerFocusedColumn)
    }

    /// Closing snaps the viewport to where the abandoned scroll would have rested, which the outgoing
    /// workspace then remembers.
    private static func abandonTransition(_ s: inout State) -> [Effect] {
        guard let monitor = s.monitors.focused, s.motion.isTransitioning(on: monitor) else { return [] }
        return [.endTransition(monitor, fade: s.closeTransition(on: monitor))]
    }

    // Floating

    /// The override is tri-state, so `float off` tiles a window macOS classed as a dialog or panel. A
    /// floated window keeps the frame it had.
    private static func handleFloat(_ s: inout State, _ toggle: Toggle) -> [Effect] {
        guard let focused = s.world.focusedWindow, s.world.windows[focused] != nil else { return [] }
        // `float off` tiles a drawer's window; `on` falls through, floating it where it stands.
        if s.world.drawer(holding: focused) != nil, !toggle.resolved(current: false) {
            return tileDrawerWindow(&s, focused)
        }
        let current = s.world.isFloating(focused)
        guard toggle.resolved(current: current) != current else {
            // `float on` over a window macOS floated is still a choice, which `isFloatedByChoice` reads.
            // `float off` over a tiled window records nothing: nothing would read it differently.
            if current { s.world.setFloating(focused, true) }
            return []
        }

        guard !current else {                       // floating → tiled: an arrival, like a de-minimize
            let before = strandedGeometry(&s)
            let beside = tiledAnchor(s)
            s.world.setFloating(focused, false)
            // Still off the strip (its app is hidden, or it is minimized): nothing to animate into.
            guard s.world.participatesInTiling(focused), !before.isEmpty else {
                return reassertTruthPlane(&s)
            }
            // No `.focus`: it already holds focus, and re-asserting it can make an app raise a different
            // window.
            return arriveOnLayout(&s, focused, beside: beside, old: before, announcingFocus: false)
        }

        // Tiled to floating: a departure, but focus stays on the window.
        return departFromLayout(&s, focused) { $0.world.setFloating(focused, true) }
    }

    private static func handleHoistClicked(_ s: inout State, _ id: WindowId) -> [Effect] {
        guard s.world.isFloatedByChoice(id), s.world.isOnScreen(id) else { return [] }
        let moved = s.world.focusedWindow != id
        s.world.setFocus(id)
        // A raise whether or not focus moves: an app can lift another window over the one holding its
        // keyboard, which is how a float can be buried while it is the focused window.
        if !moved { s.world.noteActivation(id) }
        return [.focus(id), .raise(id)]
    }

    /// Only the stacking is written, and only on the wrong side: the float, when nothing emira placed is
    /// over it, or the placed window that is.
    private static func foldStackRead(_ s: inout State, _ id: WindowId, over: [WindowId]) {
        guard s.world.isFloatedByChoice(id), s.world.isOnScreen(id),
              let frame = s.world.windows[id]?.frame else { return }
        let order = StackOrder(s.world)
        let drawnOver = over.filter { s.world.placedOnScreen.contains($0) }
        let rankedOver = s.world.placedOnScreen.contains { placed in
            guard let other = s.world.windows[placed]?.frame, other.intersects(frame) else { return false }
            return order.isInFront(placed, of: id)
        }
        if drawnOver.isEmpty, rankedOver {
            s.world.noteActivation(id)
        } else if let missed = drawnOver.first(where: { !order.isInFront($0, of: id) }) {
            s.world.noteActivation(missed)
        }
    }

    /// The reveal a Dock click gets, but nothing moved focus for us, so the `.focus` is ours.
    private static func handlePeekClicked(_ s: inout State, _ id: WindowId) -> [Effect] {
        guard s.peeks.contains(where: { $0.window == id }) else { return [] }
        return revealAcrossWorkspaces(&s, id) + [.focus(id)]
    }

    // Placement

    /// The reveal with nothing travelling: a display change, a config reload, a focus landing off the
    /// strip.
    private static func reveal(_ s: inout State, _ id: WindowId, center: Bool) -> [Effect] {
        guard let (monitor, metrics) = s.acting() else { return [] }
        let start = s.viewport.offset.current
        let offset = center
            ? s.layout.scrollOffsetToCenter(window: id, metrics: metrics)
            : s.layout.scrollOffsetToReveal(window: id, from: start, metrics: metrics)
        if s.motion.isTransitioning(on: monitor) {
            // A window with no column (a float taking focus) reveals to nowhere: keep the destination.
            let end = offset ?? s.viewport.offset.target
            return driveTransition(&s, on: monitor, to: end,
                                   scope: s.layout.sweptWindowIds(from: start, to: end, metrics: metrics))
        }
        if let offset { s.motion.snapViewport(to: offset, on: monitor) }
        return reassertTruthPlane(&s)
    }

    // The animated scroll

    private static func scrollReveal(_ s: inout State, to id: WindowId, center: Bool) -> [Effect] {
        guard let (monitor, metrics) = s.acting() else { return [] }
        let start = s.viewport.offset.current

        if s.motion.isTransitioning(on: monitor) {
            // Asked at the destination, so a column already framed there re-aims nothing: a magnetized
            // rest isn't a minimal reveal, and the echo of the focus its settle emitted would undo it.
            let destination = s.viewport.offset.target
            guard let framed = revealedOffset(s, of: id, from: destination, metrics: metrics,
                                              center: center),
                  !approximatelyEqualScalar(framed, destination) else { return [] }
            return driveTransition(&s, on: monitor, to: framed,
                                   scope: s.layout.sweptWindowIds(from: start, to: framed,
                                                                  metrics: metrics))
        }

        guard let end = revealedOffset(s, of: id, from: start, metrics: metrics,
                                       center: center) else { return [] }

        if approximatelyEqualScalar(end, start) {
            return reassertTruthPlane(&s)               // already in view → snap, no cover
        }

        guard s.config.coverMode.covers else {
            s.motion.snapViewport(to: end, on: monitor)
            return reassertTruthPlane(&s)
        }

        let scope = s.layout.sweptWindowIds(from: start, to: end, metrics: metrics)
        guard !scope.isEmpty else {                 // defensive: nothing to cover → snap
            s.motion.snapViewport(to: end, on: monitor)
            return reassertTruthPlane(&s)
        }
        return driveTransition(&s, on: monitor, to: end, scope: scope)
    }

    /// The one place a session is opened or re-aimed; the caller decides whether to snap instead.
    private static func driveTransition(_ s: inout State, on monitor: MonitorId, to end: Double,
                                        scope: [WindowId]) -> [Effect] {
        guard s.motion.isTransitioning(on: monitor) else {
            s.motion.openTransition(scope: scope, on: monitor)
            aimViewport(&s, at: end, on: monitor)
            // In the same head batch as the captures, so the activation round trip overlaps the capture
            // head rather than being serialized behind it.
            return captures(s, scope, on: monitor) + guardPins(&s, on: monitor)
        }
        aimViewport(&s, at: end, on: monitor)
        return growTransition(&s, on: monitor, scope: scope)
    }

    /// The aim is the caller's: a lift aims differently from a command, and a drained sample doesn't aim
    /// at all.
    private static func growTransition(_ s: inout State, on monitor: MonitorId,
                                       scope: [WindowId]) -> [Effect] {
        let newcomers = s.motion.extendTransition(scope: scope, on: monitor)
        var effects: [Effect] = captures(s, newcomers, on: monitor)
        // Before the re-teleport: a retarget can sweep in a window over a pin, and moving it first is
        // what the fence exists to stop.
        effects += guardPins(&s, on: monitor)
        if s.motion.mayPlace(on: monitor) { effects += teleportBehindCover(&s, on: monitor) }
        return effects
    }

    /// A window is at risk where it is or where the teleport will put it, so the landing is read at the
    /// aimed offset: `placements()` answers at the live one until the cover is up.
    private static func guardPins(_ s: inout State, on monitor: MonitorId) -> [Effect] {
        guard let metrics = s.metrics(of: monitor), !metrics.pins.isEmpty,
              let shown = s.monitors.shown(on: monitor),
              let scope = s.motion.transition(of: monitor)?.windows else { return [] }
        let drawn = Set(scope)
        let landing = s.workspaces[shown].targetFrames(
            scrollOffset: s.motion.offset(of: monitor).target, metrics: metrics)
        for pin in metrics.pinFrames where !drawn.contains(pin.window) {
            // A drawer stands over pins, so it's never a reason to bring one forward.
            let over = scope.filter { id in
                id != pin.window && s.world.drawer(holding: id) == nil
                    && (s.world.windows[id]?.frame.intersects(pin.frame) == true
                        || landing[id]?.intersects(pin.frame) == true)
            }
            guard !over.isEmpty else { continue }
            s.motion.requirePin(pin.window, over: over, on: monitor)
        }
        return askNextPin(&s, on: monitor)
    }

    /// One pin at a time: two focus requests in flight supersede each other on the shell's record.
    static func askNextPin(_ s: inout State, on monitor: MonitorId) -> [Effect] {
        // A pin released meanwhile has no band; left queued, it would hold the teleport until
        // `holdTimeout`.
        while let (next, over) = s.motion.nextPinToConfirm(on: monitor) {
            guard let band = fenceBand(s, next, on: monitor) else {
                s.motion.confirmPin(next, on: monitor)
                continue
            }
            // Recorded where the order is decided, not at the echo: two apps' notifications have no
            // order between them.
            s.world.noteActivation(next)
            return [.confirmFocus(next, over: over, within: band)]
        }
        return []
    }

    /// What a fenced window must stand clear over: a pin's band, or an open drawer's frame.
    private static func fenceBand(_ s: State, _ id: WindowId, on monitor: MonitorId) -> Rect? {
        if let side = s.world.pins[id]?.side { return s.metrics(of: monitor)?.pinFrame(side) }
        guard let open = s.openDrawer, open.monitor == monitor, s.world.drawers[open.name] == id else {
            return nil
        }
        return s.drawerTarget(open.name, id, on: monitor)
    }

    /// Both paths bump the display's `retargetGeneration`, so a redirect re-arms its hold timer either
    /// way. A window trip, even inside a switch: the switch is the workspaces' travel, and the aim is the
    /// strip's. The one place a scroll pinches: a lift's glide and a drained sample aim by other paths,
    /// and a strip scaling under the fingers would no longer follow them.
    private static func aimViewport(_ s: inout State, at end: Double, on monitor: MonitorId) {
        guard animates(s, .window) else { return s.motion.snapViewport(to: end, on: monitor) }
        let offset = s.motion.offset(of: monitor)
        // Travel is measured from where the strip is, so a press mid-flight pulls back for what's left.
        // An aim at the destination already held is no new scroll, and restarting would delay the pop.
        if pinches(s, .window), !approximatelyEqualScalar(end, offset.target),
           let metrics = s.metrics(of: monitor) {
            s.motion.beginScrollPinch(travel: abs(end - offset.current), width: metrics.workingArea.width,
                                      settings: s.config.windowPinch, under: s.config.spring, on: monitor)
        }
        s.motion.retargetViewport(to: end, on: monitor)
    }

    /// The recorded size decides whether a kept still may stand in.
    static func captures(_ s: State, _ ids: [WindowId], on monitor: MonitorId) -> [Effect] {
        ids.map { .capture(monitor, $0, size: s.world.windows[$0]?.frame.size ?? .zero) }
    }

    /// Named after every cover: a window the transition resized no longer fits the still its head batch
    /// filmed.
    private static func keptStills(_ s: State, on monitor: MonitorId) -> [Effect] {
        guard s.config.coverMode.standsIn else { return [] }
        var kept: [WindowId: Size] = [:]
        if let metrics = s.metrics(of: monitor), let shown = s.monitors.shown(on: monitor) {
            let offset = s.motion.offset(of: monitor).current
            let near = s.workspaces[shown].sweptWindowIds(from: offset, to: offset, metrics: metrics)
            for id in near + metrics.pinFrames.map(\.window) {
                kept[id] = s.world.windows[id]?.frame.size
            }
        }
        // A drawer's next cover is its next opening or closing, on whichever display.
        for id in s.world.drawers.values { kept[id] = s.world.windows[id]?.frame.size }
        return [.keepStills(monitor, kept)]
    }

    /// One place, so "where will this rest" and "is it already there" can't answer differently.
    private static func revealedOffset(_ s: State, of id: WindowId, from offset: Double,
                                       metrics: LayoutMetrics, center: Bool) -> Double? {
        s.layout.scrollOffsetToFrame(window: id, from: offset, metrics: metrics, center: center)
    }

    // The trackpad scroll

    /// Screens of strip per full sweep of the pad, roughly what macOS's own three-finger swipe moves.
    static let trackpadGain: Double = 3

    /// Scaled by the content area, so a sweep moves the same share of visible strip on any display. The
    /// one place the direction applies, so a distance and a velocity can't disagree about which way is
    /// forward.
    private static func trackpadPoints(_ travel: Double, _ metrics: LayoutMetrics,
                                       _ direction: TrackpadScrollDirection) -> Double {
        travel * direction.sign * metrics.contentArea.width * trackpadGain
    }

    /// The capture head overlaps the first finger travel at no cost: the cover's first blit is wherever
    /// the fingers have got to.
    private static func beginTrackpadScroll(_ s: inout State) -> [Effect] {
        guard s.config.trackpadScroll.isLive, case .idle = s.trackpadScroll else { return [] }
        guard s.config.coverMode.covers else { return [] }
        // The acting display, not the one under the cursor: the fingers aren't on a screen.
        guard let (monitor, metrics) = s.acting() else { return [] }
        guard s.layout.kind == .strip else { return [] }
        let start = s.motion.offset(of: monitor).current
        let scope = s.layout.sweptWindowIds(from: start, to: start, metrics: metrics)
        // A session with nothing to capture would never raise, and under the hand no deadline would
        // end it.
        guard !scope.isEmpty else { return [] }
        s.trackpadScroll = .dragging(monitor)
        return driveTransition(&s, on: monitor, to: start, scope: scope)
    }

    /// No teleport and no aim: the reals stay put for the whole drag, and the lift pays the placement.
    private static func driveTrackpadScroll(_ s: inout State, by travel: Double) -> [Effect] {
        guard case .dragging(let monitor) = s.trackpadScroll,
              let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return [] }
        let strip = s.workspaces[shown]
        let start = s.motion.offset(of: monitor).current
        // Hard ends, as everywhere else in emira: no rubber band.
        let points = trackpadPoints(travel, metrics, s.config.trackpadScrollDirection)
        let end = strip.clampScrollOffset(start + points, metrics: metrics)
        s.motion.driveViewport(to: end, on: monitor)
        // The shoulder is the lookahead: a finger takes far longer to cross a column than a capture.
        let newcomers = s.motion.extendTransition(
            scope: strip.sweptWindowIds(from: start, to: end, metrics: metrics), on: monitor)
        return captures(s, newcomers, on: monitor)
    }

    /// A glide is a critically damped spring aimed `v/ω` ahead, which decays as `e^(−ωt)` with no
    /// overshoot, so the throw isn't a second tunable.
    private static func endTrackpadScroll(_ s: inout State, velocity: Double) -> [Effect] {
        guard case .dragging(let monitor) = s.trackpadScroll else { return [] }
        // Dropped first: it un-suspends the hold deadline, which the aim below then arms fresh.
        s.trackpadScroll = .idle
        guard let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return [] }
        let strip = s.workspaces[shown]
        let start = s.motion.offset(of: monitor).current
        let speed = trackpadPoints(velocity, metrics, s.config.trackpadScrollDirection)

        // Projected under either style: a flick lands where it would have coasted to, at once under
        // `snap`.
        let projected = start + speed / s.config.glideSpring.naturalFrequency

        let rest: Double
        let spring: SpringParams
        switch s.config.trackpadScroll {
        case .magnet:
            // The projection only chooses the column, which then arrives under the spring like any
            // other.
            rest = strip.magnetScrollOffset(nearest: projected, metrics: metrics,
                                            centered: s.config.centerFocusedColumn)
            spring = s.config.spring
        case .free, .off:
            rest = strip.clampScrollOffset(projected, metrics: metrics)
            spring = s.config.glideSpring
        }

        if animates(s, .window) {
            s.motion.glideViewport(to: rest, velocity: speed, under: spring, on: monitor)
        } else {
            s.motion.snapViewport(to: rest, on: monitor)
        }

        // The rest is known, so the whole remaining travel is captured in one batch rather than a
        // trickle chasing the glide.
        var effects = growTransition(&s, on: monitor,
                                       scope: strip.sweptWindowIds(from: start, to: rest,
                                                                   metrics: metrics))
        effects += focusAfterTrackpadScroll(&s, on: monitor, restingAt: rest)
        return effects
    }

    /// Focus moves only if its column is off screen at the rest, to the top window of the column
    /// nearest the centre: the leading edge can be a sliver the user isn't looking at.
    private static func focusAfterTrackpadScroll(_ s: inout State, on monitor: MonitorId,
                                                 restingAt rest: Double) -> [Effect] {
        guard let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return [] }
        let layout = s.workspaces[shown]
        let strip = layout.strip(metrics: metrics)
        let onScreen = strip.visibleColumnIndices(viewportWidth: metrics.contentArea.width,
                                                  offset: rest)
        if let focused = s.world.focusedWindow, let column = layout.columnIndex(ofWindow: focused),
           onScreen.contains(column) { return [] }
        let centre = rest + metrics.contentArea.width / 2
        func distance(_ i: Int) -> Double {
            let (x, width) = strip.span(of: i)
            return abs(x + width / 2 - centre)
        }
        // Ascending indices, and `min(by:)` keeps the first minimum, so a tie takes the leading column.
        guard let target = onScreen.min(by: { distance($0) < distance($1) }),
              let window = layout.columns[target].windowIds.first,
              window != s.world.focusedWindow else { return [] }
        s.world.setFocus(window)
        // No `.raise`, as across columns in `handleFocus`.
        return [.focus(window)]
    }

    // The animated resize

    private static func handleCycleWidth(_ s: inout State) -> [Effect] {
        if let pinned = focusedPin(s) {
            return resizePin(&s, pinned) { pin, metrics, _ in
                (metrics.widthPresets.nextIndex(after: pin.widthPreset), nil)
            }
        }
        // Inert on a cascade, but after the pin branch: a pin is on no workspace.
        guard s.layout.kind == .strip else { return [] }
        return resizeFocusedColumn(&s) { layout, column, metrics, from in
            // Rungs a pin squeezes to the column's current width are passed over: a press always shows.
            let next = metrics.widthPresets.nextIndex(after: column.widthPreset, unlike: from) {
                metrics.squeezed(metrics.widthExtent.resolve($0))
            }
            layout.setWidthPreset(next, ofColumn: column.id)
        }
    }

    /// A structural edit: `Rect.delta` carries size as well as origin, so a height change is a
    /// displacement. The whole column re-divides, so every window in it forgets its corrections: a bound
    /// learned against the old share would hold the column at the shape it's leaving.
    private static func handleCycleHeight(_ s: inout State) -> [Effect] {
        guard s.layout.kind == .strip else { return [] }
        guard s.metrics() != nil,
              let focused = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: focused) else { return [] }

        let windowIds = s.layout.columns[index].windowIds     // a copy; read before the mutation
        let old = actingSnapshot(s)

        s.workspaces.cycleHeight(of: focused, through: s.config.heightPresets)
        s.world.forgetCorrections(of: windowIds)

        // A cycle landing on the same height is silent but still stores the selection, so the next
        // press acts at once.
        return finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                    focused: focused, mover: focused, animatingFrom: old)
    }

    /// A backstop for apps that accept any size; the real bound is what the app answers.
    public static let minimumColumnWidth: Double = LayoutMetrics.minimumColumnWidth

    /// The delta comes off the resolved width, not the stored intent, which would open a dead zone
    /// wherever an app refused a size. The clamp can stop a resize but never reverse one. Only this verb
    /// has the detent: a preset is an exact intent, and ½ has to stay ½.
    private static func handleResizeColumn(_ s: inout State, by delta: SizeDelta,
                                           sign: Double) -> [Effect] {
        if let pinned = focusedPin(s) {
            return resizePin(&s, pinned) { pin, metrics, from in
                let travel = delta.resolved(available: metrics.nominalArea.width)
                let width = Swift.max(from + sign * travel, LayoutMetrics.minimumColumnWidth)
                switch delta {
                case .percent:
                    return (pin.widthPreset, metrics.widthExtent.proportion(of: width) ?? .fixed(width))
                case .points:
                    return (pin.widthPreset, .fixed(width))
                }
            }
        }
        guard s.layout.kind == .strip else { return [] }
        // The resting offset, to pair with the resting widths `layout` still holds: mid-flight the two
        // describe different strips, and the notch is a fact about the one being left.
        let offset = s.viewport.offset.target
        let detent = s.config.resizeDetent
        let centered = s.config.centerFocusedColumn
        return resizeFocusedColumn(&s) { layout, column, metrics, from in
            // A step is a share of the nominal area, the same pinned or not; the ceiling and the notch
            // are about the room left.
            let usable = metrics.contentArea.width
            let ceiling = Swift.max(usable, from)
            let floor = Swift.min(minimumColumnWidth, from)
            var travel = delta.resolved(available: metrics.nominalArea.width)
            if detent, let notch = layout.resizeDetent(ofColumn: column.id, growing: sign > 0,
                                                       metrics: metrics, offset: offset,
                                                       centered: centered) {
                travel = Swift.min(travel, notch)     // only ever shorter: a detent catches, it never pulls
            }
            let shown = Swift.min(Swift.max(from + sign * travel, floor), ceiling)
            // Stored unsqueezed, and in the unit the user typed.
            let width = metrics.unsqueezed(shown, keeping: layout.nominalWidth(of: column, metrics: metrics))
            let intent: PresetSize
            switch delta {
            case .percent: intent = metrics.widthExtent.proportion(of: width) ?? .fixed(width)
            case .points:  intent = .fixed(width)
            }
            layout.setWidthOverride(intent, ofColumn: column.id)
        }
    }

    /// The strip's fullscreen, not macOS's. A window rather than a column: one with stackmates is
    /// expelled into its own, and its `Fullscreen` record puts it back.
    private static func handleFullscreen(_ s: inout State, _ toggle: Toggle) -> [Effect] {
        guard let metrics = s.metrics(),
              let focused = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: focused) else { return [] }

        let column = s.layout.columns[index]      // a copy; never re-read after a mutation
        // `fullscreen on` over the solo rule adopts it: nothing moves, but the next window opened leaves
        // it alone.
        if column.fullscreen?.origin == .solo, toggle.resolved(current: true) {
            var record = column.fullscreen ?? .plain
            record.origin = .asked
            s.layout.setFullscreen(record, ofColumn: column.id)
            return []
        }
        // Before anything is written: `fullscreen on` twice must not overwrite the record with the
        // arrangement fullscreen itself created.
        guard toggle.resolved(current: column.isFullscreen) != column.isFullscreen else { return [] }

        // The one size-changing verb a cascade keeps: no expel and no anchor, since its slots hold one
        // window each and nothing scrolls.
        if s.layout.kind == .stack {
            let old = actingSnapshot(s)
            s.layout.setFullscreen(column.isFullscreen ? nil : .plain, ofColumn: column.id)
            return finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                        focused: focused, mover: focused, animatingFrom: old)
        }

        return column.isFullscreen
            ? leaveFullscreen(&s, focused, column, metrics)
            : enterFullscreen(&s, focused, column, at: index, metrics)
    }

    /// The anchor names the current column, which survives an expel, at the scroll's target.
    private static func enterFullscreen(_ s: inout State, _ focused: WindowId, _ column: ColumnLayout,
                                        at index: Int, _ metrics: LayoutMetrics) -> [Effect] {
        let anchor = Fullscreen.Anchor(
            column: column.id,
            dx: s.layout.strip(metrics: metrics).leftEdge(of: index) - s.viewport.offset.target)

        guard column.windowIds.count > 1,
              let row = column.windowIds.firstIndex(of: focused) else {
            // Alone in its column: nothing to expel, so a pure resize.
            return resizeFocusedColumn(&s) { layout, column, _, _ in
                layout.setFullscreen(Fullscreen(anchor: anchor), ofColumn: column.id)
            }
        }

        // With stackmates, a structural edit — and the growth rides it rather than the width spring,
        // since the popped-out column is born at 100% and never resizes.
        let old = actingSnapshot(s)
        // In place, the column it leaves sliding right, so the anchor does not move under it.
        let edit = s.workspaces.extract(window: focused, toNewColumnAt: index)
        guard edit.moved, let popped = s.layout.columnIndex(ofWindow: focused) else { return [] }
        s.layout.setFullscreen(Fullscreen(stack: .init(column: column.id, row: row), anchor: anchor),
                               ofColumn: s.layout.columns[popped].id)
        return finishStructuralEdit(&s, edit, focused: focused, mover: focused, animatingFrom: old)
    }

    /// Each half of the record applies only if its column is still on the strip.
    private static func leaveFullscreen(_ s: inout State, _ focused: WindowId, _ column: ColumnLayout,
                                        _ metrics: LayoutMetrics) -> [Effect] {
        let record = column.fullscreen ?? .plain

        guard let stack = record.stack, s.layout.columnIndex(withId: stack.column) != nil else {
            // Nothing to merge back into: a pure resize down the width stack. The anchor still applies —
            // only this column's width changed, not the strip's shape.
            return resizeFocusedColumn(&s, framedAt: restoredOffset(s, record.anchor, metrics)) {
                layout, column, _, _ in layout.setFullscreen(nil, ofColumn: column.id)
            }
        }

        let old = actingSnapshot(s)
        // Cleared before the merge, so a merge that no-ops still leaves a width the user can act on.
        s.layout.setFullscreen(nil, ofColumn: column.id)
        let edit = s.layout.move(window: focused, toColumn: stack.column, at: stack.row)
        // Read *after* the merge: the strip is a column shorter, so the anchor's left edge has moved.
        return finishStructuralEdit(&s, edit, focused: focused, mover: focused, animatingFrom: old,
                                    framedAt: restoredOffset(s, record.anchor, metrics))
    }

    /// `nil` if the column has gone. Clamped here because the animated path never reaches
    /// `reassertTruthPlane`'s clamp, and the distance can point past the strip's origin.
    private static func restoredOffset(_ s: State, _ anchor: Fullscreen.Anchor?,
                                       _ metrics: LayoutMetrics) -> Double? {
        guard let anchor, let i = s.layout.columnIndex(withId: anchor.column) else { return nil }
        return s.layout.clampScrollOffset(s.layout.strip(metrics: metrics).leftEdge(of: i) - anchor.dx,
                                          metrics: metrics)
    }

    /// Opens a transition even when the viewport doesn't move, since the width itself animates.
    /// `retarget` writes the new intent, given the column as it was and its resolved width; `framedAt`
    /// is a resting offset to use instead of the reveal.
    private static func resizeFocusedColumn(
        _ s: inout State,
        framedAt: Double? = nil,
        _ retarget: (inout Layout, ColumnLayout, LayoutMetrics, Double) -> Void
    ) -> [Effect] {
        guard let (monitor, metrics) = s.acting(),
              let focused = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: focused) else { return [] }

        let column = s.layout.columns[index]
        // Resolved, not raw preset: for a column an app has already widened, the preset is not where
        // the layers are.
        let fromWidth = s.layout.resolvedWidth(of: column, metrics: metrics)

        // Asked *before* the width changes: what is on screen under the geometry we are leaving.
        let start = s.viewport.offset.current
        let departing = s.layout.visibleWindowIds(scrollOffset: start, metrics: metrics)

        retarget(&s.layout, column, metrics, fromWidth)
        // The question, not the answer: `metrics.uncorrected` is what a `SizeCorrection` is keyed on.
        let toWidth = s.layout.resolvedWidth(ofColumn: column.id, metrics: metrics.uncorrected) ?? fromWidth

        // The stored intent still moved, so a later press acts at once. `framedAt` can be skipped: a
        // full-width column already rests at its anchor.
        guard !approximatelyEqualScalar(fromWidth, toWidth) else { return reassertTruthPlane(&s) }

        // The user asked again, so ask the app again: limits track what a window is currently showing.
        s.world.forgetCorrections(of: column.windowIds)
        guard let asked = s.metrics() else { return reassertTruthPlane(&s) }

        // A resize scrolls too: a column that just grew may no longer fit where it was.
        let revealed = s.config.centerFocusedColumn
            ? s.layout.scrollOffsetToCenter(window: focused, metrics: asked)
            : s.layout.scrollOffsetToReveal(window: focused, from: start, metrics: asked)
        let end = framedAt ?? revealed ?? start

        let scope = scopeUnion(s, departing,
                               s.layout.sweptWindowIds(from: start, to: end, metrics: asked),
                               drawnBy: monitor)

        // No cover to make, or an empty scope: resize at once, on the same final width.
        guard s.motion.isTransitioning(on: monitor)
                || (s.config.coverMode.covers && !scope.isEmpty) else {
            s.motion.snapViewport(to: end, on: monitor)
            return reassertTruthPlane(&s)
        }

        // Under `snap` there's no animator, so the cover's first frame resolves to the finished width.
        if animates(s, .window) {
            s.motion.animateColumnWidth(column.id, from: fromWidth, to: toWidth,
                                        params: s.config.spring, on: monitor)
        }
        return driveTransition(&s, on: monitor, to: end, scope: scope)
    }

    /// The cover's z-order, bottom to top, and the one place it's decided: placement order across
    /// workspaces, and the desktop's own order within a cascade. Only what `monitor` can draw, besides
    /// `carrying`, which it draws from the geometry of the display it reached, and `including` (pins),
    /// which go on top.
    private static func scopeUnion(_ s: State, _ a: [WindowId], _ b: [WindowId],
                                   drawnBy monitor: MonitorId,
                                   carrying crossing: WindowId? = nil,
                                   including extras: [WindowId] = []) -> [WindowId] {
        let wanted = Set(a).union(b)
        let owned = Set(s.monitors.owned(of: monitor))
        let placed = s.workspaces.placementOrder(shown: s.monitors.shownWorkspaces)
            .flatMap { name -> [WindowId] in
                let layout = s.workspaces[name]
                let ids = layout.allWindowIds.filter {
                    wanted.contains($0) && ($0 == crossing || owned.contains(name))
                }
                return layout.kind == .stack ? s.stackingOrder(of: ids) : ids
            }
        return placed + extras.filter { !placed.contains($0) }
    }

    /// Replaces the session's landing wait with the scoped windows the pass moved.
    private static func teleportBehindCover(_ s: inout State, on monitor: MonitorId) -> [Effect] {
        return placeTruthPlane(&s, replacingFor: monitor)
    }

    /// A frame for every binding, as `Effect.extendCover` requires: ownership can move under a fixed
    /// scope, so a binding with no geometry here is hidden, never skipped.
    private static func emitLayerFrames(_ s: State, on monitor: MonitorId) -> [Effect] {
        guard let metrics = s.metrics(of: monitor), let shown = s.monitors.shown(on: monitor),
              let session = s.motion.transition(of: monitor) else { return [] }
        var frames = s.workspaces.naturalFrames(shown: shown, among: s.monitors.owned(of: monitor),
                                                scrollOffset: s.motion.offset(of: monitor).current,
                                                metrics: metrics,
                                                widths: s.motion.currentColumnWidths)
        for pin in metrics.pinFrames { frames[pin.window] = pin.frame }
        for binding in session.bindings where s.world.drawer(holding: binding.window) != nil {
            frames[binding.window] = s.drawerPresentation(of: binding.window, on: monitor)
        }
        // A window handed to another display is still this cover's to draw, at the frame the display
        // holding it gives, so both covers draw one journey.
        for id in session.carried where frames[id] == nil {
            guard let home = s.monitors.monitor(of: s.workspaces.workspace(of: id) ?? shown),
                  let frame = naturalFrame(s, of: id, on: home,
                                           widths: s.motion.currentColumnWidths) else { continue }
            frames[id] = frame
        }
        // A cover still capturing has no layers to scale. The shell scales the whole strip.
        guard !session.bindings.isEmpty else { return [] }
        var effects: [Effect] = session.pinch.map { [.setCoverScale(monitor, $0.scale.current)] } ?? []
        guard let dissolve = session.dissolve else {
            return effects + session.bindings.map { binding in
                guard let frame = frames[binding.window] else { return .hideLayer(binding.layer) }
                return .setLayerFrame(binding.layer,
                                      frame.displaced(by: s.motion.displacement(of: binding.window)))
            }
        }
        // A dissolve draws every workspace still present where it stands on screen — at its remembered
        // scroll, against this display, whichever display holds it now — and each at its presence. A
        // mover keeps its displacement and is drawn whole.
        var standing: [WorkspaceName: [WindowId: Rect]] = [:]
        func frame(of id: WindowId, on home: WorkspaceName?) -> Rect? {
            guard let home, home != shown, dissolve.presence(of: home) > 0 else { return frames[id] }
            if standing[home] == nil {
                standing[home] = s.workspaces[home].naturalFrames(
                    scrollOffset: s.workspaces[scrollOffsetOf: home], metrics: metrics,
                    widths: s.motion.currentColumnWidths)
            }
            return standing[home]?[id]
        }
        for binding in session.bindings {
            let home = s.workspaces.workspace(of: binding.window)
            guard let rect = frame(of: binding.window, on: home) else {
                effects.append(.hideLayer(binding.layer))
                continue
            }
            let presence = dissolve.movers.contains(binding.window) ? 1
                : home.map(dissolve.presence(of:)) ?? 1
            effects += [.setLayerFrame(binding.layer,
                                       rect.displaced(by: s.motion.displacement(of: binding.window))),
                        .setLayerOpacity(binding.layer, presence)]
        }
        return effects
    }

    private static func maybeCloseTransition(_ s: inout State, on monitor: MonitorId,
                                             holding contents: MonitorContents) -> [Effect] {
        guard s.motion.isReadyToClose(on: monitor, holding: contents,
                                      hand: s.trackpadScroll) else { return [] }
        return [.endTransition(monitor, fade: s.closeTransition(on: monitor))]
    }

    private static func closeSettledTransitions(_ s: inout State) -> [Effect] {
        var effects: [Effect] = []
        for monitor in s.motion.transitioningMonitors {
            effects += maybeCloseTransition(&s, on: monitor, holding: s.contents(of: monitor))
        }
        return effects
    }

    private static func focusedPin(_ s: State) -> WindowId? {
        guard let focused = s.world.focusedWindow, let pin = s.world.pins[focused],
              pin.monitor == s.monitors.focused else { return nil }
        return focused
    }

    /// Only a window on the shown strip: an anchor elsewhere is no place this workspace can act, and
    /// restoring focus to it would switch the desktop.
    static func tiledAnchor(_ s: State) -> WindowId? {
        for candidate in [s.world.focusedWindow, s.world.lastTiledFocus] {
            if let candidate, s.layout.columnIndex(ofWindow: candidate) != nil { return candidate }
        }
        return nil
    }

    /// `lastFocus`, not `tiledAnchor`: the rules want a window on screen, which a float is, not a place
    /// on the strip. It can outlive its window being minimized, hidden or left on another workspace, so
    /// on screen is asked.
    private static func arrivalAnchor(_ s: State, of snapshot: WindowSnapshot) -> WindowArrival.Anchor? {
        guard let id = arrivalOpener(s, of: snapshot), let anchor = s.world.windows[id] else { return nil }
        return WindowArrival.Anchor(bundleId: anchor.bundleId, frame: anchor.frame)
    }

    /// The window an arrival opened out of, as the rules read it.
    private static func arrivalOpener(_ s: State, of snapshot: WindowSnapshot) -> WindowId? {
        guard !snapshot.wasAlreadyOpen, let id = s.world.lastFocus, s.world.isOnScreen(id) else { return nil }
        return id
    }

    /// Empty with no display known, which callers read as nothing to place.
    static func strandedGeometry(_ s: inout State) -> [StructuralSnapshot] {
        return actingSnapshot(s)
    }

    /// `keepingWidth` gives the column the width the window already has rather than the first rung, for
    /// the launch scan. `framingFocus` frames whatever holds focus rather than the newcomer.
    static func arriveOnLayout(_ s: inout State, _ id: WindowId, beside anchor: WindowId?,
                                      old: [StructuralSnapshot], width: PresetSize? = nil,
                                      keepingWidth: Bool = false,
                                      announcingFocus: Bool = true,
                                      framingFocus: Bool = false,
                                      leavingDrawer: Bool = false) -> [Effect] {
        s.reconcileTiling(insertingAfter: anchor)
        let announce: [Effect] = announcingFocus ? [.focus(id)] : []
        // A window that didn't join a column has nothing to animate; ordinary placement still runs.
        guard s.layout.columnIndex(ofWindow: id) != nil else { return reassertTruthPlane(&s) + announce }
        // Before the geometry below is read, so an adopted window travels to its place on the strip
        // rather than also resizing on the way.
        seedWidth(&s, id, to: width, keepingExisting: keepingWidth)
        // After the seed: reversed, the seed's `setWidthOverride` would clear the rule's shadow.
        s.applySoloFullscreen(on: s.monitors.shown)

        let opened = s.world.windows[id]?.frame
        let seeded = opened.map { frame in old.map { $0.including(id, at: frame) } } ?? old
        let edit = LayoutEdit(moved: true, destroyedColumn: nil)
        return finishStructuralEdit(&s, edit, focused: framingFocus ? s.world.focusedWindow : id,
                                    mover: id, animatingFrom: seeded,
                                    leavingDrawer: leavingDrawer ? id : nil) + announce
    }

    /// Out of view, the desktop follows it only if it holds focus or `focusing` is set; ⌘H undone leaves
    /// that to its app's focus report.
    private static func returnFromAway(_ s: inout State, _ id: WindowId, focusing: Bool,
                                       _ back: (inout State) -> Void) -> [Effect] {
        let before = strandedGeometry(&s)
        let beside = tiledAnchor(s)
        back(&s)
        guard s.world.participatesInTiling(id) else { return reassertTruthPlane(&s) }
        guard !before.isEmpty else {
            if focusing { s.world.setFocus(id) }
            return []
        }
        s.reconcileTiling(insertingAfter: beside)
        guard let home = s.workspaces.workspace(of: id), home != s.monitors.shown else {
            if focusing { s.world.setFocus(id) }
            return arriveOnLayout(&s, id, beside: beside, old: before, announcingFocus: focusing,
                                  framingFocus: true)
        }
        s.applySoloFullscreen(on: home)
        guard focusing || s.world.focusedWindow == id else { return reassertTruthPlane(&s) }
        // Focus moves inside the switch, which reads the outgoing strip's focus to remember it.
        return switchWorkspace(&s, to: home, focusing: id,
                               animatingFrom: snapshots(s, of: [host(s, home)]),
                               announcingFocus: focusing)
    }

    /// A rule's width wins over the one inferred at launch.
    private static func seedWidth(_ s: inout State, _ id: WindowId, to width: PresetSize?,
                                  keepingExisting: Bool) {
        if let width {
            guard let index = s.layout.columnIndex(ofWindow: id) else { return }
            s.layout.setWidthOverride(width, ofColumn: s.layout.columns[index].id)
        } else if keepingExisting {
            keepExistingWidth(&s, id)
        }
    }

    /// Not `arriveOnLayout`'s path: the window never joins the strip in view, so nothing on screen
    /// moves. A window opened now is followed there, as a Dock click is; the launch scan's is silent.
    private static func arriveOnWorkspace(_ s: inout State, _ snapshot: WindowSnapshot,
                                          at destination: WorkspaceName,
                                          width: PresetSize? = nil) -> [Effect] {
        // `reconcile` admits every newcomer to the focused strip, so this is a move from there, after a
        // width that `move` carries across.
        s.reconcileTiling()
        seedWidth(&s, snapshot.id, to: width, keepingExisting: snapshot.wasAlreadyOpen)
        s.move(window: snapshot.id, to: destination,
               insertingAfter: s.workspaces[lastFocusOf: destination])
        // The destination alone: the strip in view is back to the population it had.
        s.applySoloFullscreen(on: destination)

        guard !snapshot.wasAlreadyOpen else { return reassertTruthPlane(&s) }
        // Focus moves inside the switch, which reads the outgoing strip's focus to remember it.
        return switchWorkspace(&s, to: destination, focusing: snapshot.id, animatingFrom: [])
    }

    /// Stored as a proportion, so the clamp to the working width survives a display change.
    private static func keepExistingWidth(_ s: inout State, _ id: WindowId) {
        guard let metrics = s.metrics(), metrics.nominalArea.width > 0,
              let index = s.layout.columnIndex(ofWindow: id),
              let width = s.world.windows[id]?.frame.width, width > 0 else { return }
        // `proportion(of:)` inverts `resolve`, so the window gets its own width back rather than one the
        // gap term moved.
        let fitted = Swift.min(width, metrics.nominalArea.width)
        s.layout.setWidthOverride(metrics.widthExtent.proportion(of: fitted) ?? .fixed(fitted),
                                  ofColumn: s.layout.columns[index].id)
    }

    /// A float has no column or index, so `recent` and `anchor` are the whole of its answer. `leaving`
    /// are passed over, and a column holding nothing else for the nearest beyond it, rightward first.
    static func successor(_ layout: Layout, column: ColumnId?, at index: Int?,
                                  recent: WindowId?, anchor: WindowId?,
                                  passingOver leaving: Set<WindowId> = []) -> WindowId? {
        let stays = { !leaving.contains($0) }
        if let column, let i = layout.columnIndex(withId: column),
           let mate = layout.columns[i].windowIds.first(where: stays) {
            return mate                                 // the column outlived the window: stay in it
        }
        guard let index, !layout.columns.isEmpty else {
            return [recent, anchor].compactMap { $0 }.first(where: stays)
                ?? layout.allWindowIds.first(where: stays)
        }
        let at = Swift.min(index, layout.columns.count - 1)
        let nearest = layout.columns[at...] + layout.columns[..<at].reversed()
        return nearest.lazy.compactMap { $0.windowIds.first(where: stays) }.first
    }

    /// `app`'s windows are leaving too, so focus isn't handed to them. `leave` is a closure so the
    /// snapshot is taken while the window is still tiled.
    static func departFromLayout(_ s: inout State, _ id: WindowId,
                                        passingOver app: String? = nil,
                                        _ leave: (inout State) -> Void) -> [Effect] {
        let index = s.layout.columnIndex(ofWindow: id)
        let column = index.map { s.layout.columns[$0].id }
        let old = actingSnapshot(s)

        leave(&s)
        // The departed window's own lag is measured against a layout that no longer places it.
        s.motion.removeWindowAnimator(id)
        s.reconcileTiling()
        // Before the geometry below is read, so a survivor left alone widens under the same cover the
        // departure opens rather than snapping after it.
        s.applySoloFullscreen(on: s.monitors.shown)

        // Chosen before framing, since the viewport aims at it.
        var refocus: [Effect] = []
        if let next = successor(s.layout, column: column, at: index,
                                recent: s.world.lastFocusedOnScreen(on: s.monitors.focused),
                                anchor: tiledAnchor(s),
                                passingOver: app.map { Set(s.world.windowIds(inApp: $0)) } ?? []) {
            if s.world.focusedWindow == nil {
                s.world.setFocus(next)
                refocus = [.focus(next)]
            } else if s.world.lastTiledFocus == nil {
                // A float stays focused, so only the memory moves, and only now is the vacated place known.
                s.world.noteTiledFocus(next)
            }
        }

        guard !old.isEmpty, let column, let focused = s.world.focusedWindow else {
            return reassertTruthPlane(&s) + refocus
        }
        let destroyed = s.layout.columnIndex(withId: column) == nil ? column : nil
        let edit = LayoutEdit(moved: true, destroyedColumn: destroyed)
        return finishStructuralEdit(&s, edit, focused: focused, mover: nil,
                                    animatingFrom: old) + refocus
    }

    // The window's own resize handle
    //
    // Adopted on release, not live: re-tiling under every frame would trade writes with the drag at the
    // slowest app's pace, and no cover can hide the window the user is looking at.

    /// A backstop, as `minimumColumnWidth` is; the real bound is what the app answers.
    public static let minimumWindowHeight: Double = 80

    /// Armed means a button is down and nothing has moved under it yet, which excludes our own echoes,
    /// an app resizing itself and the stackmates a placement shifts mid-drag. A report matching the
    /// optimistic frame says nothing.
    private static func driftedUnderHand(_ s: State, _ id: WindowId, _ frame: Rect) -> Bool {
        guard s.drag.isArmed, s.world.isOnScreen(id),
              let known = s.world.windows[id]?.frame else { return false }
        return !approximatelyEqual(known, frame)
    }

    private static func standsWhereItPlacedItself(_ s: State, _ id: WindowId) -> Bool {
        let placed = s.world.participatesInTiling(id) || s.world.drawer(holding: id) != nil
        return !placed || alreadyRefused(s, id)
    }

    private static func alreadyRefused(_ s: State, _ id: WindowId) -> Bool {
        guard let refused = s.world.refusedFrames[id] else { return false }
        let target = s.openDrawer.flatMap { open in
            s.world.drawers[open.name] == id ? s.drawerTarget(open.name, id, on: open.monitor) : nil
        } ?? s.workspaces.targetFrames(s.placements())[id]
        return target.map { approximatelyEqual(refused, $0) } ?? false
    }

    /// Silent for a drag that only moved the window: on its own display that would have to mean
    /// inserting it there. The observed size is the intent, not a delta on the target, which also holds
    /// for a window already refusing its target.
    private static func adoptDraggedSize(_ s: inout State) {
        guard s.config.interactiveResize, let id = s.drag.subject,
              let observed = s.world.windows[id]?.frame else { return }
        if s.world.isPinned(id) { return adoptPinnedWidth(&s, id, observed) }

        // A cascade has no rung to write a drawn size to, so the window is taken back.
        guard s.world.participatesInTiling(id),
              let (name, column) = s.workspaces.column(containing: id),
              s.workspaces[name].kind == .strip,
              let monitor = s.monitors.monitor(of: name),
              let metrics = s.metrics(of: monitor),
              let target = s.workspaces.targetFrames(s.placements())[id] else { return }

        let grewWide = !approximatelyEqualScalar(observed.width, target.width)
        let grewTall = !approximatelyEqualScalar(observed.height, target.height)
        guard grewWide || grewTall,
              !carried(observed, from: s.drag.grabbedAt ?? target) else { return }

        let from = s.workspaces[name].resolvedWidth(of: column, metrics: metrics)
        if grewWide { adoptWidth(&s, observed.width, of: column, on: name, metrics) }
        if grewTall { adoptHeight(&s, observed, target, id, column, metrics, on: name) }

        // The user asked again, so ask the apps again.
        s.world.forgetCorrections(of: column.windowIds)

        // A column grows rightward whichever edge is pulled, so a left-edge drag moves the viewport by
        // the difference.
        guard grewWide, !approximatelyEqualScalar(observed.minX, target.minX),
              let corrected = s.metrics(of: monitor),
              let to = s.workspaces[name].resolvedWidth(ofColumn: column.id, metrics: corrected)
        else { return }
        s.motion.snapViewport(to: s.motion.offset(of: monitor).current + (to - from), on: monitor)
    }

    /// A resize holds an edge or a corner. A size that came with a move is macOS fitting the window to a
    /// smaller display.
    private static func carried(_ observed: Rect, from grabbed: Rect) -> Bool {
        func moved(_ low: Double, _ high: Double, from grabbedLow: Double, _ grabbedHigh: Double) -> Bool {
            let lowHeld = approximatelyEqualScalar(low, grabbedLow)
            let highHeld = approximatelyEqualScalar(high, grabbedHigh)
            let resized = !approximatelyEqualScalar(high - low, grabbedHigh - grabbedLow)
            return resized ? !lowHeld && !highHeld : !lowHeld
        }
        return moved(observed.minX, observed.maxX, from: grabbed.minX, grabbed.maxX)
            || moved(observed.minY, observed.maxY, from: grabbed.minY, grabbed.maxY)
    }

    private static func dropAcrossDisplays(_ s: inout State) -> [Effect]? {
        guard let id = s.drag.subject, s.world.participatesInTiling(id),
              let dropped = s.world.windows[id]?.frame,
              let home = s.workspaces.workspace(of: id), let from = s.monitors.monitor(of: home),
              let to = s.world.monitor(drawing: dropped), to != from,
              let destination = s.monitors.shown(on: to) else { return nil }
        s.drag = .idle
        // The window in the hand is the one being moved, whatever focus last reported.
        s.monitors.focus(from)
        s.world.setFocus(id)
        let effects = moveToWorkspace(&s, destination, follow: true, droppedAt: dropped)
        // A move the verb declines is a drop like any other, which the next pass takes back.
        return effects.isEmpty ? nil : effects
    }

    /// Clamped as `grow` and `shrink` are, which can stop the adoption short but never reverse it.
    private static func adoptWidth(_ s: inout State, _ width: Double, of column: ColumnLayout,
                                   on name: WorkspaceName, _ metrics: LayoutMetrics) {
        let from = s.workspaces[name].resolvedWidth(of: column, metrics: metrics)
        let available = metrics.contentArea.width
        let clamped = Swift.min(Swift.max(width, Swift.min(minimumColumnWidth, from)),
                                Swift.max(available, from))
        var strip = s.workspaces[name]
        let stored = metrics.unsqueezed(clamped, keeping: strip.nominalWidth(of: column, metrics: metrics))
        strip.setWidthOverride(metrics.widthExtent.proportion(of: stored) ?? .fixed(stored),
                               ofColumn: column.id)
        s.workspaces[name] = strip
    }

    /// Width only, since a pin is full height, and no viewport compensation, since a band is nailed to
    /// the display's edge.
    private static func adoptPinnedWidth(_ s: inout State, _ id: WindowId, _ observed: Rect) {
        guard let pin = s.world.pins[id], let metrics = s.metrics(of: pin.monitor),
              let from = metrics.pinWidth(pin.side),
              !approximatelyEqualScalar(observed.width, from) else { return }
        // The floor stops an adoption short but never reverses it; `pinWidth` applies the ceiling.
        let width = Swift.max(observed.width, Swift.min(minimumColumnWidth, from))
        s.world.setPinWidth(id, preset: pin.widthPreset,
                            override: metrics.widthExtent.proportion(of: width) ?? .fixed(width))
        // The user asked again, so ask the app again.
        s.world.forgetCorrections(of: [id])
    }

    /// The neighbour on the dragged edge goes back to auto, which makes this a divider drag: with every
    /// height fixed a column over-subscribes, and repeated drags walk the last window off the screen.
    private static func adoptHeight(_ s: inout State, _ observed: Rect, _ target: Rect,
                                    _ id: WindowId, _ column: ColumnLayout,
                                    _ metrics: LayoutMetrics, on name: WorkspaceName) {
        let stack = column.windowIds
        // Which edge moved names the neighbour. A window at the end of the stack has none on that side,
        // and the clamp below keeps it inside the column.
        let above = !approximatelyEqualScalar(observed.minY, target.minY)
        if let row = stack.firstIndex(of: id) {
            let next = above ? row - 1 : row + 1
            if stack.indices.contains(next) { s.workspaces.clearHeightIntent(of: stack[next]) }
        }
        // Every other window keeps at least the backstop; their real floors come back as corrections.
        let others = Double(stack.count - 1)
        let room = metrics.contentArea.height - others * (metrics.windowGap + minimumWindowHeight)
        let height = Swift.min(Swift.max(observed.height, minimumWindowHeight),
                               Swift.max(room, minimumWindowHeight))
        s.workspaces.setHeightOverride(metrics.heightExtent.proportion(of: height) ?? .fixed(height),
                                       of: id)
    }

    // Windows that refuse the size we ask for

    /// Staleness is compared on size alone: a resting display writes at its viewport's current offset
    /// and a covered one at its target.
    private static func handlePlacementCorrected(_ s: inout State, _ id: WindowId,
                                                 requested: Rect, actual: Rect) -> [Effect] {
        s.world.updateFrame(id, to: actual)          // truth first

        // It took the size and not the place: there's no bound to learn, and re-placing would ask the
        // same question. `windowSelfPlaced` reads the refusal.
        if approximatelyEqualSize(actual.size, requested.size) {
            s.world.noteRefusedFrame(id, requested)
            return []
        }

        if let open = s.openDrawer, s.world.drawers[open.name] == id {
            return drawerPlacementCorrected(&s, id, open, requested: requested, actual: actual)
        }

        // Whichever workspace holds the window, not the focused one: a parked window elsewhere is still
        // placed by us, and ignoring its refusal would re-set it on every event, forever.
        guard let (name, column) = s.workspaces.column(containing: id),
              let monitor = s.monitors.monitor(of: name), let metrics = s.metrics(of: monitor),
              let live = s.workspaces.targetFrames(s.placements())[id],
              approximatelyEqualSize(requested.size, live.size),      // not stale
              !approximatelyEqualSize(actual.size, requested.size),   // actually about size
              let question = s.workspaces[name].uncorrectedSize(of: id, metrics: metrics)
        else { return [] }

        // A smaller answer teaches only when it answered the question — one shrink per question **on
        // either axis**, or an app always returning slightly less than asked walks its column toward
        // nothing, one placement at a time. Growing keeps learning unconditionally: too wide overlaps a
        // neighbour, too tall overlaps a stackmate, and those are the invariants the strip promises.
        if shrankOffQuestion(actual.width, requested: requested.width, question: question.width)
            || shrankOffQuestion(actual.height, requested: requested.height, question: question.height) {
            return []
        }

        let before = s.workspaces[name].resolvedWidth(of: column, metrics: metrics)
        let stackedBefore = s.workspaces[name].naturalFrames(scrollOffset: 0, metrics: metrics)
        s.world.noteCorrection(id, wanted: question, actual: actual.size)
        guard let corrected = s.metrics(of: monitor) else { return [] }
        let after = s.workspaces[name].resolvedWidth(of: column, metrics: corrected)
        springHeightChange(&s, on: name, column, from: stackedBefore, to: corrected, monitor: monitor)

        // Under a cover every layer frame is re-derived from the strip's geometry each tick, so a column
        // that changes width between two frames jumps. Put the change under the spring instead, unless
        // the window style snaps, where a jump is the style.
        if s.motion.isTransitioning(on: monitor), !approximatelyEqualScalar(before, after) {
            if animates(s, .window) {
                s.motion.animateColumnWidth(column.id, from: before, to: after,
                                            params: s.config.spring, on: monitor)
            }
            // Re-aim too: scroll targets derive from the column widths this just changed, so a session
            // keeping its old destination comes to rest past the strip's end, showing phantom desktop.
            return reaimViewport(&s, on: monitor, corrected)
        }

        return reassertTruthPlane(&s)
    }

    /// An app refusing its drawer's size is answered once: it's centred on the drawer at the size it
    /// insists on, and asked again only when the drawer's size changes.
    private static func drawerPlacementCorrected(_ s: inout State, _ id: WindowId, _ open: OpenDrawer,
                                                 requested: Rect, actual: Rect) -> [Effect] {
        guard let frame = s.drawerFrame(open.name, on: open.monitor),
              approximatelyEqualSize(requested.size, frame.size) else { return [] }   // stale
        if let known = s.world.corrections[id], approximatelyEqualSize(known.wanted, frame.size),
           approximatelyEqualSize(known.actual, actual.size) { return [] }
        s.world.noteCorrection(id, wanted: frame.size, actual: actual.size)
        return reassertTruthPlane(&s)
    }

    // Windows that refuse the nub we park them behind

    /// What's learned is the chrome, not the frame, so it survives the park slots renumbering. The size
    /// half is discarded: an app refuses a resize at a sliver that it accepts in view.
    private static func handleParkCorrected(_ s: inout State, _ id: WindowId,
                                            requested: Rect, actual: Rect) -> [Effect] {
        s.world.updateFrame(id, to: actual)          // truth first

        // An app that also moved horizontally is refusing to park, not stating a floor. The lot is the
        // desktop's, so a drawer's window reads it off the acting display.
        let owner = s.workspaces.workspace(of: id).flatMap { s.monitors.monitor(of: $0) }
            ?? (s.world.drawer(holding: id) != nil ? s.monitors.focused : nil)
        guard let monitor = owner, let metrics = s.metrics(of: monitor),
              approximatelyEqualScalar(actual.minX, requested.minX),
              actual.minY < requested.minY - Tolerance.placement
        else { return [] }

        // Measured against the lot's own bottom edge, which is the desktop's parking corner rather
        // than this window's display.
        let chrome = metrics.parkingLot.frame.maxY - actual.minY
        // Nothing new: placing again would ask the same question and trade writes with the app.
        if let known = s.world.parkFloors[id], approximatelyEqualScalar(known, chrome) { return [] }
        s.world.noteParkFloor(id, chrome: chrome)
        return reassertTruthPlane(&s)
    }

    /// Under a cover a column that re-divides between frames would jump, so the change springs as each
    /// window's displacement. Vertical only: `x` and `width` are the column-width animator's.
    private static func springHeightChange(_ s: inout State, on name: WorkspaceName,
                                           _ column: ColumnLayout,
                                           from stackedBefore: [WindowId: Rect],
                                           to corrected: LayoutMetrics, monitor: MonitorId) {
        guard s.motion.isTransitioning(on: monitor), animates(s, .window) else { return }
        let stackedAfter = s.workspaces[name].naturalFrames(scrollOffset: 0, metrics: corrected)
        for window in column.windowIds {
            guard let was = stackedBefore[window], let now = stackedAfter[window] else { continue }
            let delta = Rect(x: 0, y: was.minY - now.minY, width: 0, height: was.height - now.height)
            guard delta != .zero else { continue }
            s.motion.displaceWindow(window, by: delta, params: s.config.spring, on: monitor)
        }
    }

    /// With focus off this display's strip, the destination stands.
    private static func reaimViewport(_ s: inout State, on monitor: MonitorId,
                                      _ metrics: LayoutMetrics) -> [Effect] {
        guard let shown = s.monitors.shown(on: monitor) else { return reassertTruthPlane(&s) }
        let strip = s.workspaces[shown]
        guard let focused = s.world.focusedWindow,
              strip.columnIndex(ofWindow: focused) != nil else { return reassertTruthPlane(&s) }
        let start = s.motion.offset(of: monitor).current
        let end = (s.config.centerFocusedColumn
            ? strip.scrollOffsetToCenter(window: focused, metrics: metrics)
            : strip.scrollOffsetToReveal(window: focused, from: start, metrics: metrics))
            ?? s.motion.offset(of: monitor).target
        return driveTransition(&s, on: monitor, to: end,
                               scope: strip.sweptWindowIds(from: start, to: end, metrics: metrics))
    }

    /// The known-answer clause covers what geometry ignores: a terminal quantizing its width down leaves
    /// a gap, so its column never widens and every pass would ask again.
    private static func isAlreadyPlaced(_ world: World, _ id: WindowId,
                                        at target: Rect, question: Size?) -> Bool {
        // A frame known to be a guess is evidence of nothing.
        guard !world.unverified.contains(id) else { return false }
        guard let known = world.windows[id]?.frame else { return false }
        if approximatelyEqual(known, target) { return true }
        guard let correction = world.corrections[id], let question,
              approximatelyEqualSize(correction.wanted, question),
              approximatelyEqualSize(known.size, correction.actual)
        else { return false }
        return approximatelyEqualScalar(known.minX, target.minX)
            && approximatelyEqualScalar(known.minY, target.minY)
    }

    static func reassertTruthPlane(_ s: inout State) -> [Effect] {
        s.reconcileTiling()
        clampRestingViewports(&s)
        return placeTruthPlane(&s)
    }

    /// A display mid-transition is left to its spring. Not when centring: a centred column at the
    /// strip's end means showing space past it.
    private static func clampRestingViewports(_ s: inout State) {
        guard !s.config.centerFocusedColumn else { return }
        for id in s.monitors.ids where !s.motion.isTransitioning(on: id) {
            guard let metrics = s.metrics(of: id), let shown = s.monitors.shown(on: id) else { continue }
            let live = s.motion.offset(of: id).current
            let clamped = s.workspaces[shown].clampScrollOffset(live, metrics: metrics)
            if !approximatelyEqualScalar(clamped, live) { s.motion.snapViewport(to: clamped, on: id) }
        }
    }

    /// `replacingFor` is the display whose cover just reached the glass, whose landing wait this pass
    /// replaces. Every other wait only grows: earlier sets may be in flight, and a re-teleport that
    /// moves nothing mustn't free them.
    static func placeTruthPlane(_ s: inout State, replacingFor: MonitorId? = nil) -> [Effect] {
        let write = writeTruthPlane(&s)
        for monitor in s.motion.coveredMonitors {
            guard let scope = s.motion.transition(of: monitor)?.windows else { continue }
            let scoped = Set(scope)
            s.motion.armLandings(write.moved.filter(scoped.contains),
                                 replacing: monitor == replacingFor, on: monitor)
        }
        return write.effects
    }

    /// The reducer's only `setFrame` and `park`, which is what lets it keep `World.placedOnScreen`: a
    /// second writer would make that record a lie. The record is the choice between the two rather than
    /// the offset behind it, since a structural edit in a capture head restructures the strip with no
    /// real window moving. Frames go into `World` optimistically, so a repeated event doesn't re-emit.
    private static func writeTruthPlane(_ s: inout State) -> (effects: [Effect], moved: [WindowId]) {
        let placements = s.placements()
        var cursor = 0
        let frames = s.workspaces.targetFrames(placements, parkingFrom: &cursor)
        let questions = s.workspaces.uncorrectedSizes(placements)

        var effects: [Effect] = []
        var moved: [WindowId] = []
        var visible: Set<WindowId> = []
        var parked: [WindowId: Rect] = [:]
        var peeking: [WindowId: PeekBinding] = [:]
        for placement in placements {
            let strip = s.workspaces[placement.name]
            let owner = s.monitors.monitor(of: placement.name)
            guard s.motion.mayPlace(on: owner) else {
                // Nothing may move here yet, so its share of the record is the last completed pass's.
                visible.formUnion(strip.allWindowIds.filter(s.world.placedOnScreen.contains))
                for id in strip.allWindowIds {
                    parked[id] = s.world.parkedSlots[id]
                    peeking[id] = s.world.peeks[id]
                }
                continue
            }
            if let offset = placement.scrollOffset {
                visible.formUnion(strip.placedWindowIds(scrollOffset: offset, metrics: placement.metrics))
                // `placements()` lays an orphan out on the acting display, so that is whose edge it peeks at.
                if let monitor = owner ?? s.monitors.focused {
                    for (id, frame) in strip.peekingFrames(scrollOffset: offset, metrics: placement.metrics) {
                        peeking[id] = PeekBinding(window: id, monitor: monitor, frame: frame)
                    }
                }
            }
            for id in strip.allWindowIds {
                guard let target = frames[id] else { continue }
                if !visible.contains(id) { parked[id] = target }
                if isAlreadyPlaced(s.world, id, at: target, question: questions[id]) { continue }
                effects.append(visible.contains(id) ? .setFrame(id, target) : .park(id, target))
                s.world.noteWrite(id, to: target)      // optimistic: AX will land here (or axFailed)
                moved.append(id)
            }
        }
        // Pins are on no strip, so the walk above can't reach them, and they're on screen in every phase.
        for monitor in s.monitors.ids {
            guard let metrics = s.metrics(of: monitor) else { continue }
            let held = !s.motion.mayPlace(on: monitor)
            for pin in metrics.pinFrames {
                visible.insert(pin.window)
                let frame = pin.frame.rounded()            // whole points, as `Layout.targetFrames` writes
                guard !held,
                      !isAlreadyPlaced(s.world, pin.window, at: frame, question: nil) else { continue }
                effects.append(.setFrame(pin.window, frame))
                s.world.noteWrite(pin.window, to: frame)
                moved.append(pin.window)
            }
        }
        // A drawer's window is on no strip either: in its drawer while open, and parked after every
        // strip while closed, at its drawer's size on the acting display, where it will next open, so
        // the opening's picture already fits.
        let lot = ParkingLot(among: s.world.monitors)
        for (name, id) in s.world.drawers.sorted(by: { $0.key < $1.key }) {
            guard let window = s.world.windows[id], !window.isMinimized, !s.world.isAppHidden(of: id),
                  !s.world.fullScreen.contains(id) else { continue }
            let open = s.openDrawer.flatMap { $0.name == name ? $0 : nil }
            let target: Rect
            let question: Size?
            if let open, let frame = s.drawerTarget(name, id, on: open.monitor) {
                target = frame
                question = s.drawerFrame(name, on: open.monitor)?.size
            } else if let lot {
                let ordinal = lot.ordinal(atLeast: cursor, clearing: s.world.parkFloors[id] ?? 0)
                cursor = ordinal + 1
                let size = s.monitors.focused.flatMap { s.drawerTarget(name, id, on: $0)?.size }
                target = lot.slot(ordinal: ordinal, size: size ?? window.frame.size).rounded()
                question = nil
            } else {
                continue
            }
            // Held by any cover drawing it that may not place yet, as a strip is by its owner's.
            let held = s.motion.transitioningMonitors.contains { monitor in
                s.motion.transition(of: monitor)?.windows.contains(id) == true
                    && !s.motion.mayPlace(on: monitor)
            }
            guard !held else {
                if s.world.placedOnScreen.contains(id) { visible.insert(id) }
                parked[id] = s.world.parkedSlots[id]
                continue
            }
            if question == nil { parked[id] = target } else { visible.insert(id) }
            if isAlreadyPlaced(s.world, id, at: target, question: question) { continue }
            effects.append(question == nil ? .park(id, target) : .setFrame(id, target))
            s.world.noteWrite(id, to: target)
            moved.append(id)
        }
        // Includes windows already standing correctly, so the record is the whole desktop's.
        s.world.notePlaced(onScreen: visible, parked: parked, peeking: peeking)
        return (effects, moved)
    }

    static func approximatelyEqual(_ a: Rect, _ b: Rect,
                                           tolerance: Double = Tolerance.placement) -> Bool {
        a.isClose(to: b, within: tolerance)
    }

    /// An answer to the question itself is a fact about the app; to any other request, only about our
    /// own last concession to it.
    private static func shrankOffQuestion(_ actual: Double, requested: Double, question: Double) -> Bool {
        actual < requested - Tolerance.placement && !approximatelyEqualScalar(requested, question)
    }

    static func approximatelyEqualSize(_ a: Size, _ b: Size,
                                               tolerance: Double = Tolerance.placement) -> Bool {
        a.isClose(to: b, within: tolerance)
    }

    private static func approximatelyEqualScalar(_ a: Double, _ b: Double,
                                                 tolerance: Double = Tolerance.placement) -> Bool {
        abs(a - b) <= tolerance
    }
}
