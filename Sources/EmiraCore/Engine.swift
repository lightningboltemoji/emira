import Foundation
import EmiraMotion

// The reducer: `reduce(State, Event) -> (State, [Effect])`. Pure and framework-free — AX / Core
// Animation / ScreenCaptureKit are only named, through `Effect` — and total over `Event`.
//
// A change to the ground the strip stands on (a display change, a config reload) snaps every window to its
// target frame: nothing travelled, so there is nothing to animate. Anything that moves the strip — scroll,
// resize, structural edit, workspace switch, a window arriving or leaving, a focus we did not cause — runs
// a covered transition: capture the scoped windows, raise a layered cover, teleport the reals behind it,
// animate the layers, drop the cover when everything settles.

/// What a display's pin gate is holding back until the pin is on top: a window's focus, or focus on
/// nothing (`Effect.focusNothing`).
public enum OwedFocus: Sendable, Equatable, Codable {
    case window(WindowId)
    case nothing
}

/// The complete core state — a value type throughout, so it dumps to JSON and replays deterministically.
public struct State: Sendable, Equatable, Codable {
    /// Truth: what actually exists on the system (windows, apps, monitors, focus).
    public var world: World
    /// Structure: the 36-address workspace set — one strip per materialized workspace, plus the
    /// `ColumnId` allocator they share.
    public var workspaces: Workspaces
    /// Structure, the other axis: which display holds which workspaces, which one each is showing, and
    /// which display the user is on. Beside `workspaces` rather than inside it — the two are orthogonal
    /// facts joined by a `WorkspaceName`.
    public var monitors: Monitors
    /// Animation: the viewport-offset scroll, independent per-window motion, the transition session.
    public var motion: Motion
    /// The parsed config values the reducer reads (gaps, presets, scroll feel).
    public var config: Config
    /// What the pointer plane is owed. Two intents, neither a fact about the desktop — see `Pointer`.
    public var pointer: Pointer
    /// Whether a mouse button is down, and which window has moved under it. Beside `pointer` and not
    /// inside `world` for the same reason: nothing observes it — see `Drag`.
    public var drag: Drag
    /// Whether three fingers are on the trackpad, and whose viewport they are driving. Beside `drag`,
    /// and for its reason — see `TrackpadScroll`.
    public var trackpadScroll: TrackpadScroll
    /// The floats the shell is drawing over the desktop, bottom→top — the decision *kept*, for the
    /// reason `World.placedOnScreen` is kept. `settleHoists` re-derives it and emits the difference.
    public var hoists: [HoistBinding]
    /// The peeks the shell is drawing, by window id — kept for `hoists`' reason, and re-derived by
    /// `settlePeeks` on the same terms.
    public var peeks: [PeekBinding] = []
    /// The windows the shell is drawing the desktop back over, per display and bottom→top — kept for
    /// `hoists`' reason, and re-derived by `settleScrims` on the same terms. A display holding its set
    /// keeps its own entry while its neighbour's moves on.
    public var scrims: [MonitorId: [ScrimBinding]] = [:]
    /// The tarp each display is drawing over its parked windows — kept and re-derived with `scrims`.
    public var tarps: [MonitorId: Tarp] = [:]
    /// The displays showing a full-screen window's Space rather than their desktop — kept and re-derived
    /// with `scrims`.
    public var unshownDesktops: Set<MonitorId> = []
    /// The focus a command asked for while a pin was being brought to the top, per display. Kept on
    /// `State` rather than on the session, because **every exit owes it**: a cover that timed out, was
    /// abandoned or lost its display has no way to say so, and a debt held inside it would go with it,
    /// leaving the user typing into the pin.
    public var owedFocus: [MonitorId: OwedFocus] = [:]
    /// The pins each display's cover is staying off, so they stay live — kept for `hoists`' reason, and
    /// re-derived by `settleCoverClearing` on the same terms. Absent means flush with the display,
    /// which is every cover on a desktop that pins nothing.
    public var coverClearing: [MonitorId: [PinnedFrame]] = [:]

    /// The strip the acting monitor is showing — a projection of `workspaces` at `monitors.shown`, not
    /// a second authority. Only the cross-workspace queries bypass it: reconcile, `targetFrames`, the
    /// placement walks, the mutators that mint a `ColumnId`.
    public var layout: Layout {
        get { workspaces[monitors.shown] }
        set { workspaces[monitors.shown] = newValue }
    }

    /// A fresh, empty state. The viewport spring is seeded from the config, and so is the layout the
    /// launch address materializes in.
    public init(config: Config = Config()) {
        self.world = World()
        self.workspaces = Workspaces(kind: config.defaultLayout)
        self.monitors = Monitors()
        self.motion = Motion(viewportOffset: 0, params: config.scrollSpring)
        self.config = config
        self.pointer = Pointer()
        self.drag = .idle
        self.trackpadScroll = .idle
        self.hoists = []
    }

    /// Full memberwise init — for the reducer building a specific state, for replay, and for tests.
    /// `monitors`, `pointer`, `drag` and `trackpadScroll` default to the launch state, which is what
    /// every caller but a replay wants; they are parameters rather than hard-coded so that "full"
    /// stays true.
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

    /// The single-strip init: `layout` becomes the launch address's strip, nothing else materialized.
    public init(world: World, layout: Layout, motion: Motion, config: Config,
                pointer: Pointer = Pointer(), drag: Drag = .idle,
                trackpadScroll: TrackpadScroll = .idle) {
        self.init(world: world,
                  workspaces: Workspaces(showing: .first, strips: [.first: layout]),
                  motion: motion, config: config, pointer: pointer, drag: drag,
                  trackpadScroll: trackpadScroll)
    }

    /// Bring every strip's membership into line with the world's tiled set: departures leave every
    /// workspace, newcomers join the acting display's beside `anchor` (`Workspaces.reconcile`). Idempotent,
    /// and run at the top of every event but a tick, so a handler starts from a strip that matches `World`.
    mutating func reconcileTiling(insertingAfter anchor: WindowId? = nil) {
        workspaces.reconcile(tiledWindowIds: world.tiledWindowIds, away: world.awayWindowIds,
                             onto: monitors.shown, insertingAfter: anchor)
    }

    /// Layout metrics for one display — its working area (bounds minus its own struts) under the current
    /// config. `nil` for a display that is not attached, which is what makes every geometry query a
    /// no-op before the first `screensChanged`.
    ///
    /// The corrections and park floors are the *whole* desktop's, not the display's: they are keyed by
    /// `WindowId` and a window carries what it answered across a monitor exactly as it carries it
    /// across a workspace. So is the parking lot, for a reason of its own: a nub's body hangs off the
    /// corner it is parked at, and only one corner of the arrangement has nothing beyond it.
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

    /// The **acting** monitor's metrics — the display the user is on, which is what a verb naming no
    /// monitor lays out against. `nil` until the first `screensChanged`, so geometry commands no-op
    /// until then.
    public func metrics() -> LayoutMetrics? {
        monitors.focused.flatMap(metrics(of:))
    }

    /// The acting monitor and its metrics together — what a verb naming no monitor works against, and
    /// the one guard it needs: `nil` is a desktop with no display, where there is no correct frame to
    /// land on and nothing to open a cover over.
    public func acting() -> (monitor: MonitorId, metrics: LayoutMetrics)? {
        guard let monitor = monitors.focused, let metrics = metrics(of: monitor) else { return nil }
        return (monitor, metrics)
    }

    /// The acting monitor's viewport — the scroll every verb naming no monitor moves. Total, including
    /// with no display attached, for the reason `Monitors.shown` is.
    public var viewport: Viewport { motion.viewport(of: monitors.focused) }

    // Resolving a reference (where the two containers decide together what a verb's argument names)

    /// The address a `WorkspaceRef` names. **Absolute refs are global, relative ones are not** (D1): a
    /// name goes wherever it lives, switching displays if that is where it is — the "just work"
    /// requirement — while `next` and its kin stay inside the acting monitor's own set, because the
    /// monitor is the container and cycling should not leave it. Strictly a generalization: on one
    /// display "held here or held by nobody" is all 36 addresses.
    public func resolve(_ ref: WorkspaceRef) -> WorkspaceName {
        workspaces.resolve(ref, from: monitors.shown, within: monitors.reachable)
    }

    /// The display a `MonitorRef` names — `nil` only with none attached. Total otherwise, and
    /// **clamping rather than wrapping**, exactly as `WorkspaceRef` does: a ref with nowhere to go
    /// answers the acting monitor, which every verb reads as the no-op it is.
    public func resolve(_ ref: MonitorRef) -> MonitorId? {
        let ids = monitors.ids
        guard let acting = monitors.focused, let here = ids.firstIndex(of: acting) else { return nil }
        switch ref {
        case .index(let n):     return ids[min(max(n - 1, 0), ids.count - 1)]
        case .next:             return ids[min(here + 1, ids.count - 1)]
        case .previous:         return ids[max(here - 1, 0)]
        case .direction(let d): return nearestMonitor(from: acting, towards: d) ?? acting
        }
    }

    /// The display spatially nearest the acting one in `d`: among those whose frame centre lies
    /// strictly in `d`'s half-plane, the smallest distance along `d`'s own axis, tie-broken on the
    /// cross axis and then on enumeration order. `nil` when there is nothing that way — the desktop
    /// has an edge, where the strip does not (D2).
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

    /// The acting monitor's transition, or `nil`. The projection `layout` is, one container over.
    public var transition: TransitionSession? { motion.transition(of: monitors.focused) }

    /// The placement plan for this instant: every materialized address, in placement order, carrying
    /// the geometry it is laid out against and — for an address on screen — the offset its display's
    /// viewport is at. **Where `Monitors`, `Motion` and `Workspaces` meet**, so that the layout
    /// container can lay out a desktop of several displays without knowing that displays exist.
    ///
    /// A covered display supplies the scroll's **end** and every other display where its viewport
    /// **rests**, which is the one rule behind both placement passes: behind a raised cover the reals
    /// belong where the motion is going, everywhere else they belong where the strip is.
    ///
    /// Empty with no display attached — the placement no-op `metrics()` already gives.
    public func placements() -> [StripPlacement] {
        let shown = Set(monitors.shownWorkspaces)
        return workspaces.placementOrder(shown: monitors.shownWorkspaces).compactMap { name in
            // The fallback is unreachable while invariant 2 holds (materialized ⇒ assigned) and is an
            // answer rather than a trap: an orphan is laid out by the display the user is on.
            guard let owner = monitors.monitor(of: name) ?? monitors.focused,
                  let metrics = metrics(of: owner) else { return nil }
            let live = motion.offset(of: owner)
            return StripPlacement(name: name, metrics: metrics,
                                  scrollOffset: shown.contains(name)
                                      ? (motion.isCovered(on: owner) ? live.target : live.current)
                                      : nil)
        }
    }

    /// The animated things one display is responsible for — every window on a strip it holds, plus the
    /// columns they sit in, plus whatever its own cover still has in scope. The membership `Motion`
    /// cannot answer for itself, since its displacements and widths are keyed by ids that outlive both
    /// a workspace and a display.
    ///
    /// The scope is unioned in because a cover is answerable for everything it *draws*: a window that
    /// left this display's strips mid-transition is still sliding on its layers.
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

    /// Fold `Event.screensChanged` into all four containers. **One method, because they must move
    /// together:** `World` takes the geometry observation just reported, `Monitors` re-homes the
    /// workspaces around whatever arrived or left, every address a display ends up showing is
    /// materialized, and `Motion` drops the viewports of displays that have gone. A `World` that knows
    /// about a display `Monitors` does not is a desktop with no metrics and no route to any, so the
    /// ordering is structural rather than remembered.
    ///
    /// **A report that moves the ground takes every cover down with it**, not only the covers of the
    /// displays that left. Nothing on any screen is travelling to where it now belongs, which is the
    /// same reason a display change snaps rather than animates — and the shell rebuilds the overlay of
    /// every display a reconfiguration touched, which would otherwise strand covers nobody took down.
    ///
    /// A report that changes *nothing* changes nothing: `screensChanged` also arrives redundantly, and
    /// tearing a cover down mid-raise there would write the truth plane with nothing on the glass to
    /// hide it — the one thing the phase machine exists to prevent.
    ///
    /// - Returns: the displays owed an `endTransition` — the sessions are gone from the core, and the
    ///   overlays they were drawing on have to be told.
    @discardableResult
    public mutating func setMonitors(_ infos: [MonitorInfo]) -> [MonitorId] {
        // Both paths below can take a session down — a display that left carries its own away, and a
        // reconfiguration closes every cover on the desktop — so the join runs on either.
        defer { dropStrandedLatch() }
        let moved = !describesSameDisplays(as: infos)
        if moved { bankViewports() }
        // Both read before the report is folded, the one moment either can still be asked: after it
        // `World` holds the new main, and a departed display cannot say what it was showing. The same
        // ordering `bankViewports` runs on, for the same reason.
        let wasMain = world.mainMonitor
        let wasActing = (monitors.focused, monitors.shown)
        world.setMonitors(infos)
        monitors.reconcile(materialized: workspaces.materialized, occupied: workspaces.occupied,
                           infos: infos)
        followMainDisplay(from: wasMain, acting: wasActing)
        materializeShown()
        let departed = motion.reconcile(infos.map(\.id))
        // A pin belongs to a screen, so a screen leaving strands one. It goes to the display the user
        // is on, evicting that side if it is taken — the same "claim dispossesses" rule `show` runs on.
        let attached = Set(infos.map(\.id))
        world.rehomePins(attached: attached, onto: monitors.focused)
        // A departed display's cover never reports its cross-fade, so nothing is left to release the shape
        // it was holding — and kept, it diffs equal against the flush surface a returning display is
        // rebuilt with, whose cover would then draw over the pin. Dropped here, as the shell drops its own.
        coverClearing = coverClearing.filter { attached.contains($0.key) }
        // The same, for the same reason: the shell rebuilds a returning display's scrim empty.
        scrims = scrims.filter { attached.contains($0.key) }
        guard moved else { return departed }
        let surviving = motion.transitioningMonitors
        for monitor in surviving { motion.closeTransition(on: monitor) }
        resumeViewports()
        return departed + surviving
    }

    /// **The main display carries the user's workspace**, and only when the user was on the display
    /// that held the role — the rule is *from one main to another main*. The pair **trade**, so a dock
    /// cannot strand the strip the other screen was on; a departed old main has nothing to trade with
    /// and takes the plain `show`. What this leaves uncovered is `revealAcrossDisplays`, total where
    /// this is deliberately not.
    private mutating func followMainDisplay(from wasMain: MonitorId?,
                                            acting: (monitor: MonitorId?, shown: WorkspaceName)) {
        // No previous main is boot, and the far side of a zero-display gap, where `unattached`'s
        // adoption is already the answer and this would be a second opinion about it.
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

    // Tearing a session down (where the cover and the hand on it come apart)

    /// Close `id`'s transition and snap its viewport to its target. **One method, for the same reason
    /// `setMonitors` is one:** the trackpad latch rides on a session, and where a step touches two
    /// containers the pair is not something a caller may be trusted to remember.
    public mutating func closeTransition(on id: MonitorId?) {
        motion.closeTransition(on: id)
        dropStrandedLatch()
    }

    /// Abandon `id`'s session before its cover was ever raised — `Event.coverUnavailable`'s answer —
    /// with the same join. Refuses once the cover is up, and the latch then correctly stays.
    public mutating func abortTransition(on id: MonitorId?) {
        motion.abortTransition(on: id)
        dropStrandedLatch()
    }

    /// **The latch dies with its session.** A latch outliving the cover it rode on is the broken state
    /// — the next drained sample would drive a viewport with no cover to hide it and no clock to paint
    /// it — so this is stated once as a join over `State` rather than repeated at four teardown sites.
    /// It reads the display the *latch* names rather than the one that was closed, which is what makes
    /// it total over exits nobody has written yet.
    private mutating func dropStrandedLatch() {
        guard case .dragging(let held) = trackpadScroll,
              !motion.isTransitioning(on: held) else { return }
        trackpadScroll = .idle
    }

    /// Store every display's live scroll against the address it is showing — the write half of a
    /// workspace switch (`Engine.switchWorkspace`), applied to every screen at once.
    ///
    /// **A reconfiguration is a switch on every display**, because each may come out showing a different
    /// address: one that left hands its workspaces to a survivor, one that returns takes them back. So
    /// the same two halves apply, and this is the one that has to run *before* the containers move,
    /// while each display can still say what it was looking at. Without it a `Viewport` is the only
    /// record of where a display was scrolled to, and a viewport does not survive its display — so a lid
    /// close would return every workspace it took with it to the strip's origin.
    /// Banked at the scroll's **target**, not where it happens to be: a reconfiguration takes every
    /// cover down with it, and `closeTransition` snaps each viewport to exactly that. For a display at
    /// rest the two are the same number, so this is the resting read everywhere else.
    private mutating func bankViewports() {
        for id in monitors.ids {
            guard let shown = monitors.shown(on: id) else { continue }
            workspaces[scrollOffsetOf: shown] = motion.offset(of: id).target
        }
    }

    /// …and the read half: every display resumes at the memory of whatever it now shows. A display whose
    /// address did not change reads back the number `bankViewports` just wrote, so the common
    /// reconfiguration is an identity — and one that did, including a returning display reclaiming its
    /// workspaces, arrives where it left off.
    ///
    /// Snapping is right for the same reason a display change snaps everything else: the ground the
    /// strip stands on moved, so nothing is travelling to where it now belongs.
    private mutating func resumeViewports() {
        for id in monitors.ids {
            guard let shown = monitors.shown(on: id) else { continue }
            motion.snapViewport(to: workspaces[scrollOffsetOf: shown], on: id)
        }
    }

    /// Whether `infos` reports the geometry `World` already holds, display for display and in order —
    /// the difference between a reconfiguration and a repeat of one.
    private func describesSameDisplays(as infos: [MonitorInfo]) -> Bool {
        world.monitors.count == infos.count
            && zip(world.monitors, infos).allSatisfy {
                $0.id == $1.id && $0.frame == $1.frame && $0.struts == $1.struts
                    && $0.isMain == $1.isMain && $0.name == $1.name
            }
    }

    /// Show `name` on `id`, defaulting to the acting monitor. **One method, for the same reason
    /// `setMonitors` is one:** a display claiming an address dispossesses whichever display held it,
    /// and that display then takes one it can have — which may be an address nothing has ever
    /// materialized. So the strip the switch asked for is not the only one it owes; every address left
    /// on a screen needs one. Which of them is occupied is `Workspaces`' answer and decides the
    /// fallback, so it is supplied here rather than remembered by the caller.
    public mutating func show(_ name: WorkspaceName, on id: MonitorId? = nil) {
        monitors.show(name, on: id ?? monitors.focused, occupied: workspaces.occupied)
        materializeShown()
    }

    /// **Shown ⇒ materialized**, the invariant every cross-strip query assumes: `placementOrder(shown:)`
    /// and `targetFrames(shown:)` are handed the on-screen list, and an address in it with no strip is a
    /// name in the placement walk that answers for nothing.
    private mutating func materializeShown() {
        for name in monitors.shownWorkspaces { workspaces.materialize(name) }
    }

    /// Move a window to another address. **One method, for the same reason `setMonitors` is one:**
    /// `Workspaces.move` materializes the destination strip, and an address with a strip belongs to a
    /// display (invariant 2). A destination some display already holds keeps it, so this is also where
    /// a window sent across the desktop learns which screen it is going to.
    @discardableResult
    public mutating func move(window: WindowId, to destination: WorkspaceName,
                              insertingAfter anchor: WindowId?) -> LayoutEdit {
        let edit = workspaces.move(window: window, to: destination, insertingAfter: anchor)
        guard edit.moved else { return edit }
        monitors.assign(destination)
        return edit
    }

    /// Hand `names` to the solo rule (`Layout.applySoloFullscreen`). Called where a strip's population
    /// changes, and nowhere else: a pass over a strip this edit did not touch would re-assert the rule
    /// over a width the user has since chosen, which is why the sites name the strips they moved.
    mutating func applySoloFullscreen(on names: WorkspaceName...) {
        for name in names { workspaces[name].applySoloFullscreen(config.fullscreenWhenAlone) }
    }

    /// The same over every materialized strip — `configChanged` alone, where the setting itself moved
    /// and the intent is global. Turning it off is the same call, and lifts every shadow it raised.
    mutating func applySoloFullscreenEverywhere() {
        for name in workspaces.materialized {
            workspaces[name].applySoloFullscreen(config.fullscreenWhenAlone)
        }
    }
}

/// The pure reducer. Stateless namespace — all state travels through the `State` value.
public enum Engine {

    /// Fold one `Event` into a new `State`, emitting the `Effect`s the shell should run.
    ///
    /// The fold itself is `fold(_:_:)`; this wraps it with the one thing focus cannot report for
    /// itself. Focus reaches `World.setFocus` from a dozen paths — a command, a system event, a
    /// workspace switch, a departure's refocus, an arrival, boot — and the ring's travel is a
    /// *difference between two states*, which no single one of those paths can see.
    /// **The hide runs before the warp**, and not because of where each writes — the hide prepends and
    /// the warp appends, so the emitted order comes out the same either way. It is because the hide
    /// asks whether the command *did something*, and reads that off `effects.isEmpty`: that question is
    /// about the fold's own output, and a warp appended first would answer it `true` for a command that
    /// moved nothing. A visit the pointer was already owed is a consequence of an earlier hide, never a
    /// reason for a new one.
    public static func reduce(_ state: State, _ event: Event) -> (State, [Effect]) {
        var (next, effects) = fold(state, event)
        // Ahead of the two pointer passes, so it stays inside the fold's own presentation run and the
        // shell applies it in the same `CATransaction` the raise rides in. A cover that reached the
        // glass a frame before it was cut back would be a frame drawn over the pin.
        settleCoverClearing(into: &next, effects: &effects)
        settleFocusOnNothing(on: event, from: state, in: next, effects: &effects)
        settleGatedFocus(into: &next, effects: &effects)
        trackFocusRing(from: state, into: &next)
        hidePointer(on: event, into: &next, effects: &effects)
        warpPointer(on: event, from: state, into: &next, effects: &effects)
        settleHoists(into: &next, effects: &effects)
        settlePeeks(into: &next, effects: &effects)
        settleScrims(on: event, from: state, into: &next, effects: &effects)
        return (next, effects)
    }

    /// Take the keyboard off the window a verb has just left focusing nothing — a switch to an empty
    /// workspace, the last window sent away — since macOS still has it focused wherever it now is. A
    /// verb's only: a departure is macOS's to answer, and another app's report may already be on its way.
    private static func settleFocusOnNothing(on event: Event, from before: State, in after: State,
                                             effects: inout [Effect]) {
        guard case .command = event, before.world.focusedWindow != nil,
              after.world.focusedWindow == nil, let monitor = after.monitors.focused else { return }
        effects.append(.focusNothing(monitor))
    }

    /// Hold back the focus a command asked for while a pin is coming to the top, and pay it once the
    /// windows that could be drawn over that pin have landed. **Focusing the target is what puts its app
    /// back above the pin**, so it goes last. A debt whose session has gone falls due at once, which is
    /// how "every exit pays" holds without being repeated at each teardown site.
    private static func settleGatedFocus(into s: inout State, effects: inout [Effect]) {
        // **A gate speaks only for its own display.** The focus it holds is the one landing on the
        // screen whose band is at risk; another screen's is nothing this cover can be drawn over.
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
                // Dropped rather than retried where the window has gone: a debt is owed to a window, and
                // there is nothing to pay a window that closed while the pin was coming forward.
                guard s.world.windows[id] != nil else { continue }
                // The write reasserts a focus the core already holds, so the echo raises nothing and the
                // stacking record has to be written here — this activation is the whole point of the debt.
                s.world.noteActivation(id)
                effects.append(.focus(id))
            case .nothing:
                // A report that has since put focus on a window is newer than the debt.
                guard s.world.focusedWindow == nil else { continue }
                effects.append(.focusNothing(monitor))
            }
        }
    }

    /// The focus `effect` asks for if it is one `monitor`'s gate holds back.
    private static func gatedFocus(_ effect: Effect, on monitor: MonitorId, in s: State) -> OwedFocus? {
        switch effect {
        case .focus(let id) where host(s, holding: id) == monitor: return .window(id)
        case .focusNothing(let display) where display == monitor:  return .nothing
        default:                                                   return nil
        }
    }

    /// Keep each cover off the pins standing on it. A post-pass for `settleHoists`' reason: what a
    /// cover must leave alone is the product of the pins, the scope and the phase, and no one verb owns
    /// it. **A pin the session is already drawing is not cleared for** — it is covered, because its own
    /// frame is moving and it is a stand-in like any other window.
    private static func settleCoverClearing(into s: inout State, effects: inout [Effect]) {
        // **Only a cover that still has layers may be reshaped**, which is what keeps the pin clear
        // for the whole of a cross-fade. A cover holds its stand-ins until the fade completes, and the
        // one that just scrolled off the strip's near end is at a natural frame reaching right across
        // the pin — so growing the cover back at `endTransition` would draw that window over it for the
        // length of the fade. `crossfadeDone` is what releases it.
        for monitor in s.monitors.ids where s.motion.hasLayers(on: monitor) {
            guard let metrics = s.metrics(of: monitor) else { continue }
            let scope = Set(s.motion.transition(of: monitor)?.windows ?? [])
            let clear = metrics.pinFrames.filter { !scope.contains($0.window) }
            guard clear != s.coverClearing[monitor] ?? [] else { continue }
            s.coverClearing[monitor] = clear.isEmpty ? nil : clear
            effects.append(.setCoverClearing(monitor, clear))
        }
    }

    /// Bring the hoisted floats into line with the desktop this batch produced. A post-pass because
    /// what covers a float is the product of focus, every frame on the screen and the placement pass —
    /// there is no one verb to hang it on. Emitted only on a change, so a tick costs nothing.
    private static func settleHoists(into s: inout State, effects: inout [Effect]) {
        let next = s.hoistBindings()
        guard next != s.hoists else { return }
        s.hoists = next
        effects.append(.setHoists(next))
    }

    /// Bring the peeks into line with the placement pass this batch ran — a post-pass for
    /// `settleHoists`' reason, emitted on a change. Its timing is the pass's: a covered display records
    /// its peeks in the batch that teleports its reals, so they change under the cover with them.
    private static func settlePeeks(into s: inout State, effects: inout [Effect]) {
        let next = s.peekBindings()
        guard next != s.peeks else { return }
        s.peeks = next
        effects.append(.setPeeks(next))
    }

    /// Bring the see-through windows, the tarp and which desktops are in sight into line with this batch's
    /// desktop — a post-pass for `settleHoists`' reason, emitted on a change. **A set waits for the desktop
    /// it describes**, and goes again unchanged once that desktop has settled under it (`IMPLEMENTATION` §6).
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

    /// The windows on `monitor` whose place the window server may not have caught up with: a write
    /// still in flight, and — for as long as a cover holds its stand-ins — everything that cover is
    /// carrying, since the server trails an `axLanded` by longer than the landing takes to arrive.
    private static func movingWindows(_ s: State, on monitor: MonitorId) -> Set<WindowId> {
        var moving = Set(s.world.inFlight.filter { $0.value.contains(monitor) }.keys)
        if s.motion.hasLayers(on: monitor) {
            moving.formUnion(s.motion.transition(of: monitor)?.windows ?? [])
        }
        return moving
    }

    /// Hide the pointer while the user is working from the keyboard. A post-pass over the whole batch
    /// rather than a call in each verb, so a verb added later is covered without being told.
    ///
    /// Both gates ask *who asked*, never what moved: a **command** that **emitted something** — which
    /// also excludes a read like `dumpState` and a `focus left` into the wall. Drawn around window
    /// movement instead it would miss focus crossing two columns already on screen, which emits `.focus`
    /// alone and is the commonest thing a keyboard user does. Prepending buys the capture head and is
    /// *not* sufficient: the same batch usually ends in `.focus`, whose activation discards the hide, and
    /// `Event.appActivated` is what puts it back.
    ///
    /// **The setting going off pays the hide back here**, because it is the one exit the mouse cannot
    /// supply — a shell that has stopped watching for motion leaves a desktop with no way to get its
    /// cursor back. Stated as the invariant rather than as a list of events.
    private static func hidePointer(on event: Event, into s: inout State, effects: inout [Effect]) {
        guard s.config.hidesCursor else {
            guard s.pointer.isCursorHidden else { return }
            s.pointer.isCursorHidden = false
            effects.append(.setCursorHidden(false))
            return
        }
        guard case .command = event, !s.pointer.isCursorHidden, !effects.isEmpty else { return }
        s.pointer.isCursorHidden = true
        effects.insert(.setCursorHidden(true), at: 0)
    }

    /// Send the pointer after focus — but not until the window it is going to is under the point it will
    /// land on. A post-pass beside `trackFocusRing`, and for its reason: "focus moved" is a difference
    /// between two states that none of the dozen paths into `World.setFocus` can see.
    ///
    /// **The visit is owed until the reveal reaches its destination and paid the instant it does** — one
    /// rule for the travelling case and the still one, where a window that is not moving is there
    /// already (`revealHasReached`). Warping on the focus change itself would put the cursor on its
    /// target 250 ms before the window gets there, which is the flash the cover exists to prevent.
    ///
    /// **The source gates the owing, never the paying**: by payment time the event that booked the visit
    /// is several events ago, and `FocusOrigin` could not answer anyway, a hovered focus reducing into
    /// the same tail a commanded one does. Every focus change re-decides the debt, including one the rung
    /// declines — an older visit left standing aims the pointer at a window focus has left.
    private static func warpPointer(on event: Event, from before: State, into s: inout State,
                                    effects: inout [Effect]) {
        // A debt outlives the event that booked it, so the setting going off has to cancel one already
        // standing rather than only stopping the next — the same shape the hide's payout above has,
        // and the same reason: a reload is the one way a rung can change under an owed visit.
        guard s.config.mouseFollowsFocus != .off else { return s.pointer.pendingWarp = nil }
        // `exceptHover` exists to remove "the focus the hand was already on", and a hand on the
        // trackpad is the clearest case of that there is — so a lift's focus change is the pointer's
        // own as much as a hover is. `force` still forces, which is what it is for.
        var pointerCaused = false
        switch event {
        case .pointerEntered, .trackpadScrollEnded: pointerCaused = true
        default: break
        }
        if before.world.focusedWindow != s.world.focusedWindow {
            // A cascade owes no visit, for `handlePointerEntered`'s reason read the other way round: a
            // warp would jitter the cursor inside the same rectangle on every focus change.
            let arriving = s.world.focusedWindow.flatMap { isCascade(s, holding: $0) ? nil : $0 }
            s.pointer.pendingWarp = s.config.mouseFollowsFocus.warps(pointerCaused: pointerCaused)
                ? arriving : nil
        }
        guard let owed = s.pointer.pendingWarp, revealHasReached(owed, in: s) else { return }
        // Dropped whether or not it produces an effect: a window that closed, parked or went off-screen
        // while the cover was up is not one to send the pointer to, and nothing here retries.
        s.pointer.pendingWarp = nil
        guard s.world.isOnScreen(owed), let metrics = s.metrics(),
              let frame = s.world.windows[owed]?.frame,
              // Clamped into the working area, so a column only half revealed at the viewport's edge
              // takes the pointer to the part of itself the user can actually see.
              let target = frame.intersection(metrics.workingArea) else { return }
        effects.append(.warpPointer(into: target))
    }

    /// Whether `owed`'s reveal has come far enough to be visited: **whether its stand-in already covers
    /// the point the pointer is going to land on.** That is the earliest instant at which the cursor
    /// cannot arrive anywhere but on its own window, so it is the one this asks for.
    ///
    /// Asked of the display holding `owed` rather than of the desktop: the cover that matters is the one
    /// over the window the pointer is going to, and a cover on the other screen answers about neither.
    /// Geometry it cannot resolve reads as reached — a float, a parked column, a desktop with no display
    /// attached. None of them is a window travelling toward the pointer, and the payment's own guard is
    /// where a visit with nowhere to go is dropped.
    private static func revealHasReached(_ owed: WindowId, in s: State) -> Bool {
        let home = s.workspaces.workspace(of: owed) ?? s.monitors.shown
        guard let display = s.monitors.monitor(of: home) else { return true }
        switch s.motion.phase(of: display) {
        // Nothing on that screen is travelling: the reals are where they are going to be.
        case .idle:
            return true
        // No cover, so no real window has moved and the truth plane still describes where `owed` *was*.
        // There is no destination to measure against yet, let alone arrive at.
        case .capturing, .raising:
            return false
        // Reals teleported, layers travelling — the one phase with both numbers this needs: the
        // destination on the truth plane and the stand-in on the presentation plane.
        case .covered:
            guard let metrics = s.metrics(of: display), let frame = s.world.windows[owed]?.frame,
                  let target = frame.intersection(metrics.workingArea),
                  let presented = naturalFrame(s, of: owed, on: display,
                                               widths: s.motion.currentColumnWidths) else { return true }
            return presented.displaced(by: s.motion.displacement(of: owed)).contains(target.center)
        }
    }

    /// Seed the guide's focus ring when focus moved between two windows on the strip.
    ///
    /// Both frames are read at `scrollOffset: 0`, so the scroll cancels out of the delta — the same
    /// two-reads-one-offset rule `finishStructuralEdit` runs on. The `!=` comparison comes first, so the
    /// two `naturalFrames` calls happen only when focus actually moved, never per tick.
    private static func trackFocusRing(from before: State, into after: inout State) {
        guard after.config.guide.preview.enabled else { return after.motion.clearFocusRing() }
        guard before.world.focusedWindow != after.world.focusedWindow else { return }
        guard after.world.focusedWindow != nil else { return after.motion.clearFocusRing() }
        // Each read is the acting monitor's own — its metrics, its address, its strips. When focus
        // crossed displays those are two different screens, and the delta between them is the
        // inter-display vector: the ring flies in from the direction focus left, for free.
        guard let metrics = after.metrics(), let old = before.metrics() else { return }
        let now = after.workspaces.naturalFrames(shown: after.monitors.shown,
                                                 among: after.monitors.owned, scrollOffset: 0,
                                                 metrics: metrics)
        // A float, or a window off the strip entirely, has no frame to ring and nothing to travel to.
        guard let arriving = after.world.focusedWindow.flatMap({ now[$0] }) else { return }
        let was = before.workspaces.naturalFrames(shown: before.monitors.shown,
                                                  among: before.monitors.owned, scrollOffset: 0,
                                                  metrics: old)
        guard let leaving = before.world.focusedWindow.flatMap({ was[$0] }) else { return }
        after.motion.nudgeFocusRing(by: leaving.delta(from: arriving), params: after.config.moveSpring)
    }

    private static func fold(_ state: State, _ event: Event) -> (State, [Effect]) {
        var s = state
        // A tick changes no membership and runs at the refresh rate; everything else starts reconciled.
        if case .tick = event {} else { s.reconcileTiling() }
        switch event {

        case .command(let command):
            // A hotkey firing while three fingers are down is explicit intent, and it wins: the
            // viewport may have only one author. The samples behind it reduce to nothing, and the
            // `Ended` behind *them* finds `.idle` and returns `[]` — total in both orders.
            s.trackpadScroll = .idle
            // NB: bind effects to a local before returning. `(s, reduceCommand(&s, …))` would read
            // `s` (tuple element 0) *before* the `&s` call mutates it, returning stale state.
            let effects = reduceCommand(&s, command)
            return (s, effects)

        //
        // Ticks fire while a transition is open *or* the guide's focus ring is travelling, and are
        // inert for the strip until the cover is raised.
        case .tick(let dt):
            // The ring runs outside a cover, so it advances ahead of the gate that makes a pre-cover
            // tick inert — and never inside `advance`, which must not move the strip during a capture
            // head.
            s.motion.advanceFocusRing(by: dt)
            // One clock for every display (D9), so one tick drives every cover that is up. A display
            // still capturing is not among them: its seeds must not decay before its cover raises onto
            // them, which is what makes `advance` scoped rather than global.
            let covered = s.motion.coveredMonitors.map { (monitor: $0, contents: s.contents(of: $0)) }
            guard !covered.isEmpty else { return (s, []) }
            // Settled already ⇒ advancing moves nothing and the frame would repeat the last one. That is
            // every tick of a `snap` transition, which has no animator to advance, and the tail of a
            // `smooth` one still waiting on an AX set after its motion is over. Asked per display, so a
            // scroll on one screen does not re-blit a finished cover on the other.
            //
            // A display under the hand is never settled *for this purpose*, whatever its animators say:
            // the drain wrote its offset outright a moment ago and `driveViewport` leaves it at its own
            // target, so this is the one frame with something new to paint that `isSettled` calls done.
            // Advancing it is still a no-op — what the hand buys is the blit.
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

        // Truth-plane observations — reality folded into `World`, then re-placed

        case .windowCreated(let snapshot):
            let before = strandedGeometry(&s)
            // Read before focus moves: the new column opens beside whatever had focus.
            let beside = tiledAnchor(s)
            // Two anchors on purpose. A column opens beside a column; the rules read the window the
            // arrival came *out of*, which is often in no column at all.
            let anchor = arrivalAnchor(s, of: snapshot)
            s.world.insert(snapshot)
            // Read once, and *before* the guard below: `float` decides that guard's answer in both
            // directions — it can take a standard window off the strip and put a dialog on it.
            let rule = WindowRules.outcome(for: WindowArrival(snapshot, from: anchor),
                                           in: s.config.windowRules)
            if let float = rule.float { s.world.setFloating(snapshot.id, float) }
            // A non-tiling window (dialog/panel/sheet/float) is the app's to position — and it opened
            // *on top*, which off the strip nothing else records. `noteActivation` and not `setFocus`:
            // the taxonomy floats every dialog and popover, and most of those take no focus at all.
            guard s.world.participatesInTiling(snapshot.id) else {
                if s.world.isOnScreen(snapshot.id) { s.world.noteActivation(snapshot.id) }
                return (s, [])
            }
            // A rule may send it to another workspace entirely, in which case it never joins the strip
            // in view and this arrival has nothing to animate.
            if let assigned = rule.workspace, assigned != s.monitors.shown {
                let effects = arriveOnWorkspace(&s, snapshot, at: assigned, width: rule.width)
                return (s, effects)
            }
            s.world.setFocus(snapshot.id)   // a new window takes focus (truth tracked always)
            guard !before.isEmpty else { return (s, []) }   // no display known: nothing to place
            // Bound to a local first — the same tuple-evaluation-order trap as `.command` above.
            // A boot adoption is silent, as it is on the workspace path: a window the user opened is one
            // to bring forward, but announcing focus for each of a scan's would activate every app on
            // the machine in turn and leave the desktop wherever the enumerator happened to end.
            let effects = arriveOnLayout(&s, snapshot.id, beside: beside, old: before,
                                        width: rule.width, keepingWidth: snapshot.wasAlreadyOpen,
                                        announcingFocus: !snapshot.wasAlreadyOpen)
            return (s, effects)

        case .windowDestroyed(let id):
            // `World.remove` clears focus if it was on the departing window and retires its displacement.
            let effects = departFromLayout(&s, id) { $0.world.remove(id) }
            return (s, effects)

        case .dragBegan:
            // Arms, and nothing more. Whether anything is being dragged is answered by something
            // *moving* under the press, which no mouse-down can say — a fresh press restarts the
            // question, so this is total over the previous state rather than guarded on it.
            s.drag = .armed
            return (s, [])

        case .windowFrameChanged(let id, let frame):
            // External drift, usually a live drag. Don't fight it; `dragEnded` re-asserts the layout,
            // or adopts the size the drag left behind. A drift no hand drew is answered once the window
            // stops, which arrives as `windowSelfPlaced`.
            let drifted = driftedUnderHand(s, id, frame)
            let grabbed = s.world.windows[id]?.frame
            s.world.updateFrame(id, to: frame)
            if drifted, let grabbed { s.drag = .subject(id, from: grabbed) }
            return (s, [])

        case .windowSelfPlaced(let id):
            // A window off the strip is the app's to place, and a float that resized itself has drawn
            // exactly what it is entitled to draw.
            guard !standsWhereItPlacedItself(s, id) else { return (s, []) }
            // The pass itself is the comparison: `writeTruthPlane` diffs every window against the frame
            // the layout gives it, so a window that put itself back where it belongs costs no write.
            let effects = reassertTruthPlane(&s)
            return (s, effects)

        case .dragReleased:
            // A press that moved nothing is over; one that latched a subject is not, since the subject's
            // frames drain for some milliseconds afterwards and `dragEnded` is what reads them.
            if s.drag.isArmed { s.drag = .idle }
            return (s, [])

        case .dragEnded:
            // A window put down on another display goes there; the drop names the screen.
            if let effects = dropAcrossDisplays(&s) { return (s, effects) }
            // The adoption writes the layout's own intent, so the re-place that follows lands the
            // window where the user drew it instead of taking it back.
            adoptDraggedSize(&s)
            s.drag = .idle
            let effects = reassertTruthPlane(&s)   // a window dragged off its target snaps back
            return (s, effects)

        case .pointerEntered(let id):
            let effects = handlePointerEntered(&s, id)   // local first — the `.command` trap above
            return (s, effects)

        case .hoistClicked(let id):
            let effects = handleHoistClicked(&s, id)   // local first — the `.command` trap above
            return (s, effects)

        case .stackRead(let id, let over):
            // Nothing moves: the record is corrected, and `settleHoists` brings the pictures into line.
            foldStackRead(&s, id, over: over)
            return (s, [])

        case .peekClicked(let id):
            let effects = handlePeekClicked(&s, id)
            return (s, effects)

        case .trackpadScrollBegan:
            let effects = beginTrackpadScroll(&s)   // local first — the `.command` trap above
            return (s, effects)

        case .trackpadScrolled(let travel):
            let effects = driveTrackpadScroll(&s, by: travel)
            return (s, effects)

        case .trackpadScrollEnded(let velocity):
            let effects = endTrackpadScroll(&s, velocity: velocity)
            return (s, effects)

        case .pointerWoke:
            // The mouse moved, so the user is looking at the desktop again. Edge-triggered and
            // idempotent: the shell's anchor and the core's flag are two records of one fact, and a
            // wake that arrives with nothing hidden is the ordinary way they resynchronize.
            guard s.pointer.isCursorHidden else { return (s, []) }
            s.pointer.isCursorHidden = false
            return (s, [.setCursorHidden(false)])

        case .appActivated:
            // An app coming to the front discards a hide issued from the background, so it is
            // re-asserted for as long as one is wanted. The state does not move: nothing is decided
            // here, something has been undone. The common case is emira's own `focus` landing, which is
            // why a command that hides sees one of these a few milliseconds later.
            guard s.pointer.isCursorHidden else { return (s, []) }
            return (s, [.setCursorHidden(true)])

        case .focusChanged(let id, let origin):
            // Externally-initiated focus (Cmd-Tab, Dock click, self-activation) and the echo of our own
            // `focus` effect. Reveal it under a cover, and emit no `focus`: we did not move it.
            guard let id else {
                s.world.setFocus(nil)              // focus left every managed window
                return (s, [])
            }
            if let refusal = refuseSystemFocusEvent(s, id, origin) { return (s, refusal) }
            // Our own write onto a pin the core does not think is focused is the fence's: a stacking
            // operation, whose record of intent is `owedFocus`. Folded as a focus change it would put the
            // user on the pin for the gate's length, and every verb reading `focusedWindow` with them.
            if origin == .ours, s.world.isPinned(id), s.world.focusedWindow != id { return (s, []) }
            let effects = revealAcrossWorkspaces(&s, id)
            return (s, effects)

        case .windowMinimized(let id), .windowHidden(let id):
            // ⌘H takes the whole app, which arrives here a window at a time.
            let hiding: String? = if case .windowHidden = event { s.world.windows[id]?.bundleId } else { nil }
            let effects = departFromLayout(&s, id, passingOver: hiding) { s in
                let wasFocused = s.world.focusedWindow == id
                s.world.setMinimized(id, true)
                if wasFocused { s.world.setFocus(nil) }
            }
            return (s, effects)

        case .windowFullScreen(let id, true):
            // Not a departure: the window keeps its column and the keyboard, and macOS's own animation is
            // the whole transition. Nothing on the desktop moves, so the pass only records it off the glass.
            guard s.world.windows[id] != nil, !s.world.fullScreen.contains(id) else { return (s, []) }
            s.world.setFullScreen(id, true)
            let effects = reassertTruthPlane(&s)
            return (s, effects)

        case .windowFullScreen(let id, false):
            // Back in the column nothing moved, at the frame its app restores: the pass writes only a
            // window that came back somewhere else.
            guard s.world.fullScreen.contains(id) else { return (s, []) }
            s.world.setFullScreen(id, false)
            let effects = reassertTruthPlane(&s)
            return (s, effects)

        case .windowShown(let id, let shown):
            // Nothing moves: the fact changes what is on the screen, and the post-passes that read that
            // (`settleHoists`) bring the desktop into line with it.
            s.world.setShown(id, shown)
            return (s, [])

        case .windowDeminimized(let id):
            let effects = returnFromAway(&s, id, focusing: true) { $0.world.setMinimized(id, false) }
            return (s, effects)

        case .windowUnhidden(let id):
            let effects = returnFromAway(&s, id, focusing: false) { $0.world.setMinimized(id, false) }
            return (s, effects)

        //
        // A reload is a `screensChanged` by another route: the geometry changed without a window moving,
        // so both re-resolve the strip and keep the focused column in view.

        case .configChanged(let config):
            s.config = config
            // Into the live animator, not just stored: `Motion` seeds the spring only at construction,
            // so a feel-only change would otherwise wait for the next daemon start.
            s.motion.setScrollSpring(config.scrollSpring)
            // A seed, not a leash: what an address materializes in from here on. A workspace that
            // already exists keeps the layout it has, which the verb is what moves.
            s.workspaces.defaultKind = config.defaultLayout
            // The one pass over every strip: the setting itself moved, so the reload is what the user
            // is watching for, in both directions.
            s.applySoloFullscreenEverywhere()
            if let focused = s.world.focusedWindow {
                let effects = reveal(&s, focused, center: config.centerFocusedColumn)
                return (s, effects)
            }
            let effects = reassertTruthPlane(&s)
            return (s, effects)

        case .screensChanged(let infos):
            // A display that left took its session with it, and the overlay it was drawing on still
            // has to be told — a dismissal is the one call that is safe for a screen that is gone.
            let abandoned = s.setMonitors(infos).map { Effect.endTransition($0) }
            // Re-homing a stranded pin can evict the one already on that side back onto a strip.
            s.reconcileTiling()
            if let focused = s.world.focusedWindow {
                // **A reconfiguration may not leave focus on a strip nobody is showing** (§4): a
                // display leaving hands its workspaces to a survivor as *owned*, which parks them.
                let effects = revealAcrossDisplays(&s, focused) ?? reveal(&s, focused,
                                                                         center: s.config.centerFocusedColumn)
                return (s, abandoned + effects)
            }
            let effects = reassertTruthPlane(&s)
            return (s, abandoned + effects)

        // Effect feedback — every effect's result is just another event

        case .captureReady(let id):
            // A scoped still completes one of two waits: the *last* raises that display's cover and
            // teleports the reals behind it; one a retarget pulled into scope grows a raised cover.
            // **Untagged, so it is marked in every session waiting on it** (D10) — one still serves
            // however many covers show that window, and either of them may be the one it completes.
            s.motion.markCaptured(id)
            var effects: [Effect] = []
            for monitor in s.motion.transitioningMonitors {
                if s.motion.isReadyToRaise(on: monitor) {
                    s.motion.raiseCover(on: monitor, focused: s.world.focusedWindow)
                    guard let session = s.motion.transition(of: monitor) else { continue }
                    effects.append(.beginTransition(monitor, session.bindings))
                    effects += elevationEffects(s, on: monitor)   // z-order the bindings can't express
                    // A layer starts at its capture-time frame, which is wrong for a column captured at
                    // its park sliver. Presentation only: the reals move at `coverOnScreen`.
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
            // The window's own pixels, for a layer already standing in with older ones. No gate reads
            // this and no geometry follows from it — a window with no layer yet (its still beat the
            // raise) needs nothing either, because the raise reads the store and will find the fresh
            // one waiting there. Every layer showing it repaints: a window in two covers has one in each.
            return (s, s.motion.layerIds(for: id).map { .refreshLayer($0) })

        case .coverOnScreen(let monitor):
            // This display's cover is where the eye can see it, so the windows it shows may move. Gated
            // on the phase advancing rather than on `isCovered`: this teleport *replaces* that session's
            // landing wait, so a repeated report would free sets still in flight.
            guard s.motion.phase(of: monitor) == .raising else { return (s, []) }
            s.motion.confirmCover(on: monitor)
            // The second half of the gate. Whichever of the two facts arrives last fires the teleport;
            // when a pin is still coming forward that is `focusConfirmed`, below.
            guard s.motion.mayPlace(on: monitor) else { return (s, []) }
            let effects = teleportBehindCover(&s, on: monitor)
            return (s, effects)

        case .focusConfirmed(let id):
            // Edge-triggered on the gate opening, which is what keeps a late duplicate answer from
            // re-teleporting: the second one finds the display already clear and does nothing.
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
            // No pixels from the capture plane; raising anyway would black out that display. Nothing has
            // moved there yet, so abandon and snap — on that screen alone.
            guard s.motion.phase(of: monitor) == .capturing else { return (s, []) }
            s.abortTransition(on: monitor)          // snaps its viewport to its target
            let effects = reassertTruthPlane(&s)
            return (s, effects)

        case .axLanded(let id):
            // A real window arrived at its AX target — marked in every session waiting on it, for the
            // reason `captureReady` is untagged, and off the record the veil waits on (`settleScrims`).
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
            // A set timed out or was refused. Resolve its landing so one stuck window can't wedge the
            // cover open, and mark its recorded frame a guess so the next placement re-issues the set.
            s.world.markUnverified(id)
            s.world.noteLanded(id)
            s.motion.markLanded(id)
            let effects = closeSettledTransitions(&s)
            return (s, effects)

        case .holdTimeout(let monitor):
            // Bound the wait: close that cover regardless, letting unlanded AX sets finish in the open.
            // One deadline per display, so a hung app under one cover costs the other screen nothing.
            guard s.motion.isTransitioning(on: monitor) else { return (s, []) }
            s.closeTransition(on: monitor)
            // A session that timed out *before* its cover reached the glass never moved a window, and
            // closing it snapped the viewport to a destination nothing has travelled to. Free for a
            // covered session, which teleported at `coverOnScreen` and is already there.
            let effects = reassertTruthPlane(&s)
            return (s, [.endTransition(monitor)] + effects)

        case .crossfadeDone(let monitor):
            // The cover is fully down, so the pin it was holding clear is the desktop's again. Not at
            // `endTransition`: a fading cover is still drawing its stand-ins, and the column that just
            // scrolled off the strip's near end is at a frame reaching across the pin.
            //
            // Guarded on there being no layers, because a command arriving during a cross-fade opens a
            // *new* cover on that display — and the shape then belongs to that one, as the stills do.
            guard !s.motion.hasLayers(on: monitor) else { return (s, []) }
            var effects = keptStills(s, on: monitor)
            if s.coverClearing.removeValue(forKey: monitor) != nil {
                effects.append(.setCoverClearing(monitor, []))
            }
            return (s, effects)
        }
    }

    /// Reduce a `Command`. Total over the vocabulary: the verbs not yet built no-op cleanly.
    private static func reduceCommand(_ s: inout State, _ command: Command) -> [Effect] {
        switch command {
        case .focus(let direction):
            return handleFocus(&s, direction)

        case .centerColumn:
            // A user-initiated scroll → animate it (no focus change; just re-frame the strip). Inert on
            // a cascade, which has nothing to scroll.
            guard s.layout.kind == .strip, let focused = s.world.focusedWindow else { return [] }
            return scrollReveal(&s, to: focused, center: true)

        case .closeWindow:
            // Ask, and change nothing. The window is still there until its app says otherwise, and when
            // it does that arrives as `windowDestroyed` — the same path a user-clicked close takes, with
            // the same animated closing of ranks. Removing it here would fight the app over a window it
            // may well keep (an unsaved document puts up a sheet).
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
            // Changes nothing, because a spawn is not a fact about the desktop — and opens no
            // transition for the same reason. Whatever window the process opens announces itself as
            // `windowCreated` whenever it is ready, and *that* is what animates.
            return [.exec(line)]

        case .override(let intent):
            // Changes nothing here either: the layer and the schema that reads it are the shell's, and
            // the setting it moves comes back as `configChanged`, which is where the desktop answers.
            return [.override(intent)]

        case .debug(.move(let selector, let destination)):
            return handleDebugMove(&s, selector, to: destination)

        // The only verbs that are permanently a no-op here: the state dump and `watch` are *reads*,
        // answered out of band by the shell off `Runtime.state`. Everything else in the vocabulary does
        // something — a listed verb is a promise, since `Vocabulary.usage` is `emira --help`.
        case .debug(.state), .watch:
            return []
        }
    }

    /// Move keyboard focus. Horizontal crosses to the neighbouring column and reveals it; vertical moves
    /// within the focused column's stack (no scroll). No-op at an edge (no wrap) or on an empty strip.
    /// Untiled focus is an entry condition, not a dead end: either direction re-enters at the near
    /// end, since `World` records whatever the system says is focused, column or not.
    private static func handleFocus(_ s: inout State, _ direction: Direction) -> [Effect] {

        // Untiled because it is pinned: the layout lies one way and the display's edge the other,
        // so only one of the four directions goes anywhere. Ahead of the re-entry clause below, which
        // would otherwise read `left` off a left pin as "enter at the far end".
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
                // Past the last column: whatever is pinned that way is the next thing along the row,
                // which is what makes a pin read as a column the strip cannot scroll.
                return focusPin(&s, on: direction == .left ? .left : .right)
            }
            s.world.setFocus(target)
            // Crossing columns scrolls the strip → animate under a cover (a snap when already in view).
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

    /// `focus` on a cascade: one slot along the diagonal, in the stored order — never a promotion, so
    /// `focus left` twice cannot oscillate between two windows.
    ///
    /// **Nothing moves, so nothing is covered**: `.focus` plus `.raise`, the shape the strip's own
    /// within-a-column branch takes, and the raise is what brings a buried tile's band back into view.
    /// Focus off the cascade re-enters at the end the direction came from.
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
            // Past either end the row carries on into whatever is pinned that way, which is what makes
            // a pin read as a column the layout cannot scroll. The diagonal's own axis has no pin.
            guard direction.axis == .horizontal else { return [] }
            return focusPin(&s, on: direction == .left ? .left : .right)
        }
        let target = slots[next]
        s.world.setFocus(target)
        return [.focus(target), .raise(target)]
    }

    /// Focus whatever `side` holds, or nothing. No scroll and no cover: a pin is in view by
    /// construction, so there is no column to reveal and nothing on the strip moves.
    private static func focusPin(_ s: inout State, on side: PinSide) -> [Effect] {
        guard let monitor = s.monitors.focused, let target = s.world.pinned(on: monitor, side),
              target != s.world.focusedWindow else { return [] }
        s.world.setFocus(target)
        return [.focus(target), .raise(target)]
    }

    /// The window a pin hands the layout back to: where the user was working if that place survives,
    /// else the end nearest the pin being left.
    ///
    /// **One expression, because two things read it**: `enterLayout` moves focus to it, and
    /// `restingOffset` frames the strip on it the moment a window is pinned. If those disagreed,
    /// returning would scroll — a move the user did not ask for and cannot predict.
    private static func layoutReentry(_ s: State, on strip: Layout, from side: PinSide) -> WindowId? {
        let anchor = [s.world.focusedWindow, s.world.lastTiledFocus].compactMap { $0 }
            .first { strip.columnIndex(ofWindow: $0) != nil }
        return anchor ?? (side == .left ? strip.columns.first : strip.columns.last)?.windowIds.first
    }

    /// Focus back onto the tiled surface from the pin on `side`.
    private static func enterLayout(_ s: inout State, from side: PinSide) -> [Effect] {
        guard let entry = layoutReentry(s, on: s.layout, from: side) else { return [] }
        s.world.setFocus(entry)
        return scrollReveal(&s, to: entry, center: s.config.centerFocusedColumn) + [.focus(entry)]
    }

    /// Cycle focus through what this display holds pinned and then back to the layout — left, right,
    /// layout — skipping the sides that are empty. With one pin that is the plain toggle it reads as.
    private static func handleFocusPinned(_ s: inout State) -> [Effect] {
        guard let monitor = s.monitors.focused else { return [] }
        let held = PinSide.allCases.filter { s.world.pinned(on: monitor, $0) != nil }
        guard let first = held.first else { return [] }
        // Where in the cycle focus is: on one of the pins, or anywhere else, which is the strip.
        guard let here = s.world.focusedWindow.flatMap({ id in
            held.firstIndex { s.world.pinned(on: monitor, $0) == id }
        }) else { return focusPin(&s, on: first) }
        guard here + 1 < held.count else { return enterLayout(&s, from: held[here]) }
        return focusPin(&s, on: held[here + 1])
    }

    // Pinning (a window the display holds, on no workspace at all)
    //
    // Three shapes, and each is an edit the reducer already knows how to make. Taking a window off the
    // layout is `departFromLayout` — a float's departure with somewhere to land; putting it back is
    // `arriveOnLayout`, a de-minimize with a width to carry. Moving a pin to the other side is neither,
    // because nothing joins or leaves the strip: it is the plain geometry change, which every column on
    // the display feels because the clear area moved under them.

    /// Put the acting workspace into `kind`. **A structural edit in `finishStructuralEdit`'s exact
    /// sense**: before and after are two arrangements with no number to interpolate, so what animates is
    /// the per-window displacement and it rides the cover the edit already opens. The scope spans both
    /// geometries as every structural edit's does, which is what carries a column that was scrolled off
    /// the strip into the cascade it now belongs in.
    private static func handleSetLayout(_ s: inout State, _ kind: Layout.Kind) -> [Effect] {
        let shown = s.monitors.shown
        guard s.workspaces[shown].kind != kind else { return [] }
        let old = actingSnapshot(s)

        var layout = s.workspaces[shown]
        layout.setKind(kind)
        s.workspaces[shown] = layout
        // The strip's own rule becomes live again the moment a workspace goes back to being one, and
        // `applySoloFullscreen` declines on a cascade — so this is the whole of both directions.
        s.applySoloFullscreen(on: shown)

        // No `mover`: nothing is being carried past anything. Every tile is travelling.
        return finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                    focused: s.world.focusedWindow, mover: nil, animatingFrom: old)
    }

    /// Fold `Command.pin`. The subject is the focused window in every case but one: `off` with focus on
    /// the strip releases what the display is holding, so a pin can be let go without visiting it first.
    private static func handlePin(_ s: inout State, _ intent: PinIntent) -> [Effect] {
        guard let (monitor, metrics) = s.acting(), let focused = s.world.focusedWindow,
              s.world.windows[focused] != nil else { return [] }

        guard let side = intent.side else {
            let releasing = s.world.isPinned(focused) ? [focused]
                : PinSide.allCases.compactMap { s.world.pinned(on: monitor, $0) }
            return releasing.flatMap { unpinWindow(&s, $0) }
        }

        let held = s.world.pins[focused]
        // Already exactly where it is being asked to go: a toggle lets it go, a plain `pin left` is the
        // no-op it looks like.
        if held?.monitor == monitor, held?.side == side {
            return intent.toggles ? unpinWindow(&s, focused) : []
        }
        // Pin → pin. Nothing joins or leaves the strip, so neither half of the arrival/departure pair
        // applies; what changed is where the clear area starts, which every column feels.
        if let held {
            let old = actingSnapshot(s)
            s.world.setPin(focused, on: monitor, side: side, widthPreset: held.widthPreset,
                           widthOverride: held.widthOverride)
            guard !old.isEmpty else { return reassertTruthPlane(&s) }
            return finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                        focused: focused, mover: focused, animatingFrom: old)
        }

        // The band starts at the width the column had, both rungs of it: every action seeds something a
        // verb already owns, so `grow`, `shrink` and `cycle-width` are the pin's width control with
        // nothing new behind them. A fullscreen column lends the width it resolved to and not the flag,
        // which names an arrangement the strip is about to close over — unsqueezed, as every writer stores.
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

    /// Let one window go: it rejoins the layout beside wherever focus last was, carrying the band's own
    /// width into the column so the release is a move rather than a resize. Focus is not announced —
    /// it either already sits here or belongs somewhere else entirely, and re-asserting it is an AX set
    /// that can make an app raise a different window.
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

    /// The width verbs with a pin focused — the same two rungs a column walks, so the arithmetic is
    /// `resizeFocusedColumn`'s. A structural edit rather than a column resize, because a band changing
    /// width moves every column at once and there is no single width to put under the resize spring.
    /// No ceiling here: `LayoutMetrics.pinWidth` clamps, beside the resolution it bounds.
    private static func resizePin(
        _ s: inout State, _ id: WindowId,
        _ retarget: (PinPlacement, LayoutMetrics, Double) -> (preset: Int, override: PresetSize?)
    ) -> [Effect] {
        guard let (monitor, metrics) = s.acting(), let pin = s.world.pins[id], pin.monitor == monitor,
              let from = metrics.pinWidth(pin.side) else { return [] }
        let old = actingSnapshot(s)
        let intent = retarget(pin, metrics, from)
        s.world.setPinWidth(id, preset: intent.preset, override: intent.override)
        // A cycle that lands on the width it was already at moves nothing, and the stored rung still
        // changed, so the next press acts at once — `resizeFocusedColumn`'s contract, one container over.
        guard let after = s.metrics(of: monitor)?.pinWidth(pin.side),
              !approximatelyEqualScalar(from, after), !old.isEmpty else {
            return reassertTruthPlane(&s)
        }
        return finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                    focused: s.world.focusedWindow, mover: id, animatingFrom: old)
    }

    // Structural edits (the strip rearranged, under the cover)

    /// Everything a structural command must read off the old geometry before it destroys it. `widths` is
    /// captured once and used for *both* `naturalFrames` calls, so the scroll and any in-flight resize
    /// cancel in the difference and what survives is purely structural.
    private struct StructuralSnapshot {
        /// The display this is the geometry of. An edit that changes what two screens show carries one
        /// snapshot each, and each drives its own display's cover.
        let monitor: MonitorId
        /// The workspace this display was showing — what a pinch fades out (`Pinch`).
        let shown: WorkspaceName
        /// The in-flight column widths both calls resolve against.
        let widths: [ColumnId: Double]
        /// Where every window on every workspace **this display holds** sat under the geometry we are
        /// leaving. The offset it was read at is deliberately not kept — see `finishStructuralEdit`.
        let frames: [WindowId: Rect]
        /// What was on this display's screen under that geometry — half of the two-geometry scope.
        let departing: [WindowId]

        /// The same snapshot plus an arriving window at the frame its app just opened it at — also the
        /// frame the cover captured, so the raise does not pop.
        func including(_ id: WindowId, at frame: Rect) -> StructuralSnapshot {
            var frames = self.frames
            frames[id] = frame
            return StructuralSnapshot(monitor: monitor, shown: shown, widths: widths, frames: frames,
                                      departing: departing)
        }
    }

    /// Read one display's old geometry, after `reconcile` and the handler's guards — taken before it,
    /// the membership bridge's own churn would show up as a bogus displacement. Frames span every
    /// workspace that display holds; `departing` is the strip it is showing.
    ///
    /// `nil` for a display that is not attached, which is what makes a snapshot list empty rather than
    /// wrong when there is no geometry to leave.
    ///
    /// - Parameter travelling: an address about to change displays. **Both screens read it as their
    ///   own here**, which is invariant 4's implementation: the hand-over is two independent workspace
    ///   switches, and the destination's is a slide *in* from one screen away — which it can only be if
    ///   the geometry it is leaving already places the workspace there.
    private static func structuralSnapshot(_ s: State, on monitor: MonitorId,
                                           travelling: WorkspaceName? = nil) -> StructuralSnapshot? {
        guard let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return nil }
        let start = s.motion.offset(of: monitor).current
        let widths = s.motion.currentColumnWidths
        var drawn = s.monitors.owned(of: monitor)
        if let travelling, !drawn.contains(travelling) { drawn.append(travelling) }
        // The pins are merged in and the strips cannot supply them: a pinned window is on no strip, so
        // without this an edit that moves one has no *before* to measure its travel against. They stay
        // out of `departing`, which decides the scope — a pin that is not moving belongs in the captured
        // base, behind the hole, rather than in the cover.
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

    /// One snapshot per display an edit is about to change, deduplicated and in the order given. A
    /// cross-display verb names two and an ordinary one names the acting monitor twice over, so the
    /// dedupe is the thing that keeps "one display" the special case of "several" rather than a branch.
    ///
    /// **Empty is the snap signal**: no display attached, and every caller reads it as "land this at
    /// once" (`finishStructuralEdit`).
    private static func snapshots(_ s: State, of monitors: [MonitorId?],
                                  travelling: WorkspaceName? = nil) -> [StructuralSnapshot] {
        var seen: Set<MonitorId> = []
        return monitors.compactMap { $0 }.filter { seen.insert($0).inserted }
            .compactMap { structuralSnapshot(s, on: $0, travelling: travelling) }
    }

    /// The acting monitor's snapshot alone — what every edit that changes one screen passes.
    private static func actingSnapshot(_ s: State) -> [StructuralSnapshot] {
        snapshots(s, of: [s.monitors.focused])
    }

    /// One window's journey **between displays**, or `nil` for one that stayed.
    ///
    /// The case each display's own difference cannot see: a window handed across the desktop is missing
    /// from the *after* side on the display it left (whose strips no longer hold it) and from the
    /// *before* side on the one it reached (whose strips did not hold it yet), so each screen sees one
    /// frame and no travel — a hard cut on the arrival, a frozen layer on the departure.
    ///
    /// Both sides are natural frames, and natural frames on every display share **one global space**, so
    /// this is a single difference that both covers read. That is also why `finishStructuralEdit` seeds
    /// it once: the displacement animators are the desktop's, not a display's, and a second seed would
    /// double the travel.
    private struct Crossing {
        let window: WindowId
        /// The display now holding the window — whose viewport the arrival is aimed at.
        let to: MonitorId
        let was: Rect
        let now: Rect
    }

    /// Where `id` was in the geometry being left, and where it belongs now — `nil` unless it genuinely
    /// changed displays, which is a snapshot holding its old frame plus a *different* display holding
    /// its workspace afterwards. A window that stayed is left to the ordinary per-display difference,
    /// which already answers for it.
    private static func crossing(_ s: State, _ id: WindowId, leaving snapshots: [StructuralSnapshot],
                                 widths: [ColumnId: Double]) -> Crossing? {
        guard let source = snapshots.first(where: { $0.frames[id] != nil }), let was = source.frames[id],
              let home = s.workspaces.workspace(of: id),
              let owner = s.monitors.monitor(of: home), owner != source.monitor,
              let now = naturalFrame(s, of: id, on: owner, widths: widths) else { return nil }
        return Crossing(window: id, to: owner, was: was, now: now)
    }

    /// `id`'s presentation-plane frame on the display that holds its workspace — the same global number
    /// that display's own cover draws it at, which is what lets two covers agree about a window in
    /// flight between them. `nil` for a window on no strip, or a display with no metrics.
    private static func naturalFrame(_ s: State, of id: WindowId, on monitor: MonitorId,
                                     widths: [ColumnId: Double]) -> Rect? {
        guard let home = s.workspaces.workspace(of: id), let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return nil }
        return s.workspaces.naturalFrames(shown: shown, among: [home],
                                          scrollOffset: s.motion.offset(of: monitor).current,
                                          metrics: metrics, widths: widths)[id]
    }

    /// Move the focused window one slot. Horizontal branches on whether it has company: a window alone in
    /// its column moves the whole column one place along the strip; one with stackmates pops out into a
    /// new single-window column on that side. Vertical swaps it with a stack neighbour. No wrap, and no
    /// `.focus` effect — focus already sits on the mover, and a redundant AX set can make an app raise.
    private static func handleMoveWindow(_ s: inout State, _ direction: Direction) -> [Effect] {
        // Metrics guard before the mutation: with no display known there is no correct frame to land on.
        guard s.metrics() != nil,
              let focused = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: focused) else { return [] }

        let old = actingSnapshot(s)

        // A copy (`ColumnLayout` is a value type) — never re-read it after the mutation. Passing
        // `s.layout.columns[…]` into a `mutating` call on `s.layout` would overlap access besides.
        let column = s.layout.columns[index]
        let edit: LayoutEdit
        // A cascade has no second axis, and `move-window` mirrors `focus` there: all four directions
        // are the horizontal arm, which for the singleton columns a cascade is built from is exactly
        // "swap with the neighbouring slot" and needs no code of its own.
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
        // The mover is drawn on top of the cover. On a cascade that is right only going *forward*: a
        // tile travelling back along the diagonal is heading for a slot behind its neighbour, and
        // elevating it would make the cross-fade pop as it landed.
        let mover = cascade && !forward ? nil : focused
        return finishStructuralEdit(&s, edit, focused: focused, mover: mover, animatingFrom: old)
    }

    /// Consume/expel, exact inverses. Horizontal branches on company, the opposite way `moveWindow` does:
    /// a window alone in its column is consumed into the neighbouring column's stack; one with stackmates
    /// is expelled into a new single-window column there. Vertical is a different idea — hence the switch
    /// over `direction`, not `direction.axis`: `down` pulls the next column's top window into the bottom
    /// of this one, `up` pushes the focused window out right. At the strip's end a consume no-ops but an
    /// expel still creates its column: the strip has an origin rather than an edge.
    private static func handleConsumeOrExpel(_ s: inout State, _ direction: Direction) -> [Effect] {
        // Inert on a cascade, which never puts two windows in one slot (§7).
        guard s.layout.kind == .strip else { return [] }
        guard s.metrics() != nil,
              let focused = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: focused) else { return [] }

        let old = actingSnapshot(s)

        let column = s.layout.columns[index]      // a copy; never re-read after the mutation
        let edit: LayoutEdit
        // The window that travels — `focused` everywhere except `down`. The cover draws it on top.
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
            // The pulled window moves, not the focused one; `count` is the pre-merge stack height.
            guard s.layout.columns.indices.contains(index + 1),
                  let pulled = s.layout.columns[index + 1].windowIds.first else { return [] }
            mover = pulled
            edit = s.layout.move(window: pulled, toColumn: column.id, at: column.windowIds.count)

        case .up:
            edit = s.workspaces.extract(window: focused, toNewColumnAt: index + 1)
        }
        return finishStructuralEdit(&s, edit, focused: focused, mover: mover, animatingFrom: old)
    }

    /// Finish a structural command: retire a destroyed column's width animator, seed the per-window
    /// displacements the edit created, name the window that rides on top, and open (or ride) a transition
    /// so the strip rearranges in motion rather than in a jump.
    ///
    /// What animates is a displacement, not a position: `Layout` stays the sole authority on where each
    /// window belongs, and what goes under a spring is how far behind that answer each layer is, decaying
    /// to zero. The scope spans two geometries (visible-before ∪ swept-after), so a column the edit evicts
    /// does not slide out as a hole showing wallpaper.
    ///
    /// **One snapshot per display the edit changes, and each drives its own cover** (D7). A verb that
    /// hands a window or a workspace across the desktop changes what two screens show, and the two are
    /// two presentation planes: each decides for itself whether it has anything to animate, so one may
    /// open a cover while the other lands its share at once. On one display that is the single-cover
    /// path it always was.
    ///
    /// - Parameter mover: the window drawn on top, `nil` for a departure — the thing that moved has left.
    /// - Parameter focused: the window the viewport frames on afterwards, `nil` to keep the offset. Only
    ///   the display whose strip actually holds it frames on it; the others keep the offset they have.
    /// - Parameter snapshots: the geometry each display is leaving. Empty to snap (no display known, or
    ///   a deliberate cut).
    /// - Parameter travelling: a window this edit hands **across displays**. Named because it is the one
    ///   term of the difference no single display can compute — see `Crossing`.
    /// - Parameter framedAt: an offset to come to rest at instead of the reveal `focused` would compute —
    ///   an un-fullscreen restoring a remembered viewport rather than framing on anything. Still subject
    ///   to the no-motion snap below, so a restore to where we already are is free.
    private static func finishStructuralEdit(_ s: inout State, _ edit: LayoutEdit,
                                             focused: WindowId?, mover: WindowId?,
                                             animatingFrom snapshots: [StructuralSnapshot],
                                             travelling: WindowId? = nil,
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

        // Read against the widths the *first* snapshot captured, for the reason both `naturalFrames`
        // calls below share one set: the scroll and any in-flight resize then cancel in the difference
        // and what survives is purely the hand-over. Seeded once, before any display's own pass —
        // both covers read this one displacement (see `Crossing`).
        let crossed = travelling.flatMap {
            crossing(s, $0, leaving: snapshots, widths: snapshots[0].widths)
        }
        if let crossed, s.config.transitionMode.animates {
            s.motion.displaceWindow(crossed.window, by: crossed.was.delta(from: crossed.now),
                                    params: s.config.moveSpring, on: crossed.to)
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
            // Re-read, not carried in the snapshot: for a workspace switch it must *not* be the number
            // the snapshot was taken at, since switching snaps the offset to the incoming strip's
            // remembered scroll in between — which makes the horizontal axis cancel out of the seed.
            let start = s.motion.offset(of: monitor).current

            // **A pin is scoped exactly when its own frame moves** — pinning a window, letting one
            // go, or resizing the band. A pin standing still stays in the captured base, which is what
            // a cover with a hole in it draws around, and filming it would freeze the one window on
            // the screen that is meant to stay live.
            let movingPins = metrics.pinFrames.filter { pin in
                old.frames[pin.window].map { !approximatelyEqual($0, pin.frame) } ?? true
            }
            let scope = scopeUnion(s, old.departing,
                                   strip.sweptWindowIds(from: start, to: end, metrics: metrics),
                                   drawnBy: monitor, carrying: crossed?.window,
                                   including: movingPins.map(\.window))

            guard s.motion.isTransitioning(on: monitor)
                    || (s.config.transitionMode.covers && !scope.isEmpty) else {
                s.motion.snapViewport(to: end, on: monitor)
                snapped = true
                continue
            }

            // The second half of the difference: the new geometry, at the live offset and the *same*
            // widths. A window that changed displays appears in one side only and is skipped below —
            // correctly, since there is no single travel for it and both covers already draw it.
            var new = s.workspaces.naturalFrames(shown: shown, among: s.monitors.owned(of: monitor),
                                                 scrollOffset: start, metrics: metrics,
                                                 widths: old.widths)
            for pin in metrics.pinFrames { new[pin.window] = pin.frame }
            // What the edit moves where someone could see it — scoped only, since a window with no
            // layer has nothing to lag behind. A fact about the layout, so no mode changes it; only
            // whether it is put in motion below. The travelling window is excluded because its own
            // difference spans two displays and is already seeded above, once for both.
            let moves: [(id: WindowId, delta: Rect)] = scope.compactMap { id in
                guard id != crossed?.window, let was = old.frames[id], let now = new[id],
                      !approximatelyEqual(was, now) else { return nil }
                return (id, was.delta(from: now))
            }
            // **A display whose workspace changed pinches**, under that setting: the strips dissolve
            // where they stand rather than travel, and only a window the edit carried from the one being
            // left onto the one arriving is put in motion (`Pinch`).
            let pinching = s.config.workspaceSwitch == .pinch && s.config.transitionMode.animates
                && old.shown != shown
            let movers = Set(old.departing.filter { s.workspaces.workspace(of: $0) == shown })
            if s.config.transitionMode.animates {
                for move in moves where !pinching || movers.contains(move.id)
                    || s.workspaces.workspace(of: move.id) == nil {
                    s.motion.displaceWindow(move.id, by: move.delta, params: s.config.moveSpring,
                                            on: monitor)
                }
            }

            // An edit nothing on this screen can see needs no cover on it. The viewport is asked
            // separately because closing the strip's *last* column displaces nobody, and the crossing
            // separately again because it is the one travel not in `moves` — a window arriving on an
            // otherwise-still screen is the whole of what that display has to animate.
            let carries = crossed.map { scope.contains($0.window) } ?? false
            let scrolls = !approximatelyEqualScalar(end, start)
            // The pins are asked separately for the viewport's reason: pinning the only window on a
            // strip leaves nothing behind to displace, and the band travelling is the whole of what
            // that screen has to animate.
            guard !moves.isEmpty || !movingPins.isEmpty || carries || scrolls
                    || s.motion.isTransitioning(on: monitor) else {
                s.motion.snapViewport(to: end, on: monitor)
                snapped = true
                continue
            }

            effects += driveTransition(&s, on: monitor, to: end, scope: scope)
            if pinching {
                s.motion.beginPinch(from: old.shown, to: shown, movers: movers,
                                    width: metrics.workingArea.width, settings: s.config.pinch,
                                    on: monitor)
            }
            // After `driveTransition`: `elevate` no-ops without a session, and that is where one is
            // born. Named on every cover that draws it — a window crossing displays is on two.
            if let mover { s.motion.elevate(mover, on: monitor) }
            // The display it *left* cannot place it from its own strips; the one it reached can, and
            // marking both costs nothing (`emitLayerFrames` prefers its own geometry).
            if carries, let crossed { s.motion.carry(crossed.window, on: monitor) }
            // Emits nothing for a session still capturing, nor for a mover just pulled into scope.
            effects += elevationEffects(s, on: monitor)
            // **The edit owes this display a frame**: ticks skip a settled display, and an edit can
            // change what a raised cover draws while leaving that screen nothing to animate. Last in the
            // pass, so it reads the elevation and the carry above; idempotent where a tick does follow.
            effects += emitLayerFrames(s, on: monitor)
        }
        // One pass for however many displays landed their share at once; a display that opened a cover
        // is held back by the gate inside it and teleports at `coverOnScreen` instead.
        return snapped ? effects + reassertTruthPlane(&s) : effects
    }

    /// Where one display's viewport comes to rest after an edit: the offset revealing `focused` on the
    /// strip that display is showing, or — for a display whose strip does not hold it — where it
    /// already is, and on a display the user is not on, inside its strip. No `end == start ⇒ snap`
    /// guard: a swap in full view moves the viewport not at all.
    ///
    /// `framedAt` is the acting monitor's alone: it restores a viewport this verb remembered, and only
    /// one display can be the subject of that.
    private static func restingOffset(_ s: State, on monitor: MonitorId, focused: WindowId?,
                                      framedAt: Double?) -> Double? {
        guard let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return nil }
        let strip = s.workspaces[shown]
        let start = s.motion.offset(of: monitor).current
        // A **pin** holds focus without holding a column, so it frames nothing — and the place it
        // vacated is where `focus-pinned` hands focus back. Framing that place now is the whole of what
        // makes the return not a scroll. A float is deliberately not this: emira does not place one, so
        // re-framing would slide the strip under a window standing still.
        let subject = focused.flatMap { strip.columnIndex(ofWindow: $0) != nil ? $0 : nil }
            ?? focused.flatMap { s.world.pins[$0]?.side }
                .flatMap { layoutReentry(s, on: strip, from: $0) }
        let revealed = subject.flatMap {
            s.config.centerFocusedColumn
                ? strip.scrollOffsetToCenter(window: $0, metrics: metrics)
                : strip.scrollOffsetToReveal(window: $0, from: start, metrics: metrics)
        }
        guard monitor != s.monitors.focused else { return framedAt ?? revealed ?? start }
        // Framing nothing, a display the user is not on stays where it is — inside its strip, which the
        // edit may have shrunk: the screen a window was sent away from would otherwise come to rest
        // scrolled past its last column, and with the reals placed there.
        return revealed ?? (s.config.centerFocusedColumn
            ? start : strip.clampScrollOffset(start, metrics: metrics))
    }

    /// `Effect.elevateLayer`s for the z-order the bindings cannot express, bottom to top: a pinching cover's
    /// arriving workspace over every one leaving, then the elevated window over all. Total, so it is
    /// appended wherever the order can change — the raise, each `extendCover`, each `beginPinch`.
    private static func elevationEffects(_ s: State, on monitor: MonitorId) -> [Effect] {
        guard let session = s.motion.transition(of: monitor) else { return [] }
        let top = session.elevatedLayer
        var layers: [LayerId] = []
        if let pinch = session.pinch {
            layers = session.bindings.filter {
                s.workspaces.workspace(of: $0.window) == pinch.arriving && $0.layer != top
            }.map(\.layer)
        }
        if let top { layers.append(top) }
        return layers.map(Effect.elevateLayer)
    }

    // Workspaces (the second axis)
    //
    // A workspace switch is a structural edit in `finishStructuralEdit`'s sense: one geometric term
    // (`Workspaces.verticalOffset`) plus the call `move-window` makes.

    /// Switch to a workspace, **wherever it lives** (D1). Resolving to the one the acting monitor is
    /// already showing is a silent no-op, which is also how `next` at the top of the monitor's own set
    /// comes out — `State.resolve` clamps rather than wrapping.
    private static func handleFocusWorkspace(_ s: inout State, _ ref: WorkspaceRef) -> [Effect] {
        let destination = s.resolve(ref)
        guard destination != s.monitors.shown else { return [] }
        // Read before anything moves: the geometry the switch is about to stop being true, on the
        // display that is going to do the switching.
        return switchWorkspace(&s, to: destination, animatingFrom: snapshots(s, of: [host(s, destination)]))
    }

    /// Move the user to another display, whatever it is showing — the one verb that rearranges no
    /// strip at all. Focus lands on that address's remembered window, or on nothing, which is exactly
    /// what invariant 3 buys: an empty display can hold emira's focus, and the next window opens there.
    private static func handleFocusMonitor(_ s: inout State, _ ref: MonitorRef) -> [Effect] {
        guard let target = s.resolve(ref), target != s.monitors.focused,
              let destination = s.monitors.shown(on: target) else { return [] }
        return switchWorkspace(&s, to: destination, animatingFrom: snapshots(s, of: [target]))
    }

    /// Move the focused window to another workspace, optionally following it there. A window, not its
    /// column: one with stackmates leaves them behind. It opens beside whatever the destination was last
    /// focused on and becomes its remembered focus, so a run of moves builds a group.
    private static func handleMoveToWorkspace(_ s: inout State, _ ref: WorkspaceRef,
                                              follow: Bool) -> [Effect] {
        return moveToWorkspace(&s, s.resolve(ref), follow: follow)
    }

    /// `debug move`: put windows on `destination` the way launch puts one a rule sends elsewhere — no
    /// cover and no switch. Focus stays, unless the window holding it leaves the strip in view; then it
    /// goes where `move-to-workspace` sends it, the neighbour.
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

        // Read before anything moves: whether focus is leaving the strip in view, and if so for where.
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

    /// Move the focused window to whatever `<mon>` is showing — `move-to-workspace` with the address
    /// named by the display holding it rather than by its own letter.
    private static func handleMoveToMonitor(_ s: inout State, _ ref: MonitorRef,
                                            follow: Bool) -> [Effect] {
        guard let target = s.resolve(ref), target != s.monitors.focused,
              let destination = s.monitors.shown(on: target) else { return [] }
        return moveToWorkspace(&s, destination, follow: follow)
    }

    /// The body both move-a-window verbs share.
    ///
    /// **The destination decides how many screens change**, and nothing here has to branch on it: an
    /// address another display holds carries the window there, so both that display's geometry and this
    /// one's are snapshotted and `finishStructuralEdit` gives each the cover it turns out to need. An
    /// address nobody is showing takes the window straight to a parking lot, where there is nothing to
    /// animate and that display lands its share at once.
    private static func moveToWorkspace(_ s: inout State, _ destination: WorkspaceName,
                                        follow: Bool, droppedAt dropped: Rect? = nil) -> [Effect] {
        guard destination != s.monitors.shown,
              let moved = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: moved) else { return [] }

        // Read before the edit: the geometry it invalidates on both displays, the column's id (to tell
        // afterwards whether the departure emptied it), and its index, where focus falls back to if so.
        // The destination's owner is read before `State.move`, which is what *gives* an unassigned
        // address an owner — after it, every move would look like a same-display one.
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

        // Staying: focus left with the window, so it lands on the neighbour — or, on an emptied strip, off
        // the strip entirely, which `handleFocus`'s entry condition recovers from.
        //
        // No stack to consult: the placement pass below is what retires the moved window from
        // `placedOnScreen`, so until it runs the newest thing on screen is the window we just sent away.
        let heir = successor(s.layout, column: column, at: index, recent: nil, anchor: tiledAnchor(s))
        s.world.setFocus(heir)
        let effects = finishStructuralEdit(&s, edit, focused: heir, mover: moved, animatingFrom: old,
                                           travelling: moved)
        return heir.map { effects + [.focus($0)] } ?? effects
    }

    /// Hand the acting monitor's workspace to another display, which shows it (D3). No window changes
    /// strips: what travels is the **address**, so both screens switch — the destination to the
    /// arriving workspace, the source to whatever `Monitors` falls it back to.
    ///
    /// Invariant 4 is why this is two independent switches rather than one animation: no workspace ever
    /// travels *between* displays, so each screen runs the vertical slide it already has.
    private static func handleMoveWorkspaceToMonitor(_ s: inout State, _ ref: MonitorRef,
                                                     follow: Bool) -> [Effect] {
        guard let source = s.monitors.focused, let target = s.resolve(ref),
              target != source else { return [] }
        let travelling = s.monitors.shown

        // The live authority for the travelling address is the source's viewport, and the destination
        // reads it back out of the strip's own memory — which is how a workspace keeps its scroll and
        // its focus across the desktop (§8).
        //
        // **Before the snapshot**, which places the arriving address at its *remembered* scroll: written
        // a beat later, the difference against the live number becomes a sideways term in a slide that
        // is vertical.
        s.workspaces[scrollOffsetOf: travelling] = s.motion.offset(of: source).current
        s.workspaces[lastFocusOf: travelling] = s.world.focusedWindow.flatMap {
            s.workspaces[travelling].columnIndex(ofWindow: $0) == nil ? nil : $0
        }
        let old = snapshots(s, of: [source, target], travelling: travelling)
        // One call for both halves: the claim moves `owned` with `shown`, and the source falls back to
        // an address it can have — which may be one nothing has ever materialized, hence `State.show`.
        s.show(travelling, on: target)

        // Each display now shows its own address and needs its viewport at that address's memory.
        if let landed = s.monitors.shown(on: source) {
            s.motion.snapViewport(to: s.workspaces[scrollOffsetOf: landed], on: source)
        }
        s.motion.snapViewport(to: s.workspaces[scrollOffsetOf: travelling], on: target)

        if follow { s.monitors.focus(target) }
        // Focus follows the screen the user is on, not the workspace: staying means picking up whatever
        // the source's fallback address remembers, which is the same rule `focus-monitor` runs on.
        let landing = s.monitors.shown
        let wanted = s.workspaces[lastFocusOf: landing] ?? s.workspaces[landing].allWindowIds.first
        s.world.setFocus(wanted)
        if let wanted { s.workspaces[lastFocusOf: landing] = wanted }

        var effects = finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                           focused: wanted, mover: nil, animatingFrom: old)
        if let wanted { effects.append(.focus(wanted)) }
        return effects
    }

    /// The display a destination address switches on: the one holding it, or the acting monitor for an
    /// address nobody holds yet. The whole of D1 in one line — an absolute reference goes wherever the
    /// workspace lives, and the user goes with it.
    private static func host(_ s: State, _ destination: WorkspaceName) -> MonitorId? {
        s.monitors.monitor(of: destination) ?? s.monitors.focused
    }

    /// Whether the workspace holding `id` is a cascade — the guard the two pointer dials share. A
    /// window on no workspace (a float, a pin) is on no cascade either.
    private static func isCascade(_ s: State, holding id: WindowId) -> Bool {
        s.workspaces.workspace(of: id).map { s.workspaces[$0].kind == .stack } ?? false
    }

    /// Which display holds `id`: the one it is pinned to, the one showing its workspace, or — for a
    /// window on no workspace — the one the user is on, which is the same fallback `acting` makes.
    private static func host(_ s: State, holding id: WindowId) -> MonitorId? {
        if let pin = s.world.pins[id] { return pin.monitor }
        guard let name = s.workspaces.workspace(of: id) else { return s.monitors.focused }
        return host(s, name)
    }

    /// The body of a workspace switch — shared by `focus-workspace`, `focus-monitor`,
    /// `move-to-workspace-and-focus`, and the cross-workspace `focusChanged`. Store the live offset and
    /// strip focus into the outgoing record, move `focused`, snap the viewport to the incoming record,
    /// pick the window to focus, then place through `finishStructuralEdit` — between whose two
    /// `naturalFrames` reads those steps sit, making the seed purely vertical.
    ///
    /// **Which display switches is the address's to decide (D1).** An address another display holds is
    /// reached by going *there*: the user moves first, that display switches, and the display being left
    /// keeps showing what it was showing. An address the acting monitor holds — or one nobody holds —
    /// switches here, which is single-display behaviour to the letter.
    ///
    /// - Parameter mover: the window drawn on top; `nil` for a plain `focus-workspace`, whose strips never
    ///   overlap.
    /// - Parameter old: the geometry being left, or empty to snap (see `finishStructuralEdit`).
    /// - Parameter travelling: a window this switch carries **across displays** — `move-to-workspace-and-focus`
    ///   onto an address another screen holds, and nothing else.
    /// - Parameter announcingFocus: whether to emit `.focus`. `false` on the `focusChanged` path, where
    ///   the shell already moved focus — asking again is a redundant AX set and an echo to absorb.
    private static func switchWorkspace(_ s: inout State, to destination: WorkspaceName,
                                        focusing wanted: WindowId? = nil,
                                        mover: WindowId? = nil,
                                        animatingFrom old: [StructuralSnapshot],
                                        travelling: WindowId? = nil,
                                        announcingFocus: Bool = true) -> [Effect] {
        // Focus is leaving the address the user is on, whichever display ends up switching — and on a
        // cross-display switch that is *not* the address going off screen, so it is remembered here
        // rather than beside the outgoing strip's scroll below. Only a window on that strip is worth
        // remembering: a float has no column to return to.
        let here = s.monitors.shown
        s.workspaces[lastFocusOf: here] = s.world.focusedWindow.flatMap {
            s.workspaces[here].columnIndex(ofWindow: $0) == nil ? nil : $0
        }
        // The user moves first, so every read below is the switching display's own.
        if let owner = s.monitors.monitor(of: destination) { s.monitors.focus(owner) }

        // An unanimated switch must not leave a cover over a desktop it no longer pictures — asked of
        // the display that is about to change, which is why it follows the move.
        var effects = old.isEmpty ? abandonTransition(&s) : []

        let outgoing = s.monitors.shown
        s.workspaces[scrollOffsetOf: outgoing] = s.viewport.offset.current

        // The two halves of a switch: the monitor shows the new address (which claims it), and every
        // address left on a screen gets a strip. Neither container can do the other's half, which is
        // the join working — and the claim can re-home another display, so the halves are not 1:1.
        s.show(destination)
        s.motion.snapViewport(to: s.workspaces[scrollOffsetOf: destination], on: s.monitors.focused)

        // An empty workspace focuses nothing, written rather than skipped: focus is every verb's subject,
        // so leaving it on the strip being left aims them at a window the user cannot see. `handleFocus`
        // treats the `nil` as an entry condition.
        let target = wanted ?? s.workspaces[lastFocusOf: destination] ?? s.layout.allWindowIds.first
        s.world.setFocus(target)
        if let target { s.workspaces[lastFocusOf: destination] = target }

        effects += finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                        focused: target, mover: mover, animatingFrom: old,
                                        travelling: travelling)
        if let target, announcingFocus { effects.append(.focus(target)) }
        return effects
    }

    // The focus we did not ask for (`[focus] system-events`)

    /// Whether `[focus] system-events` refuses this focus report — and if so, the whole of the response.
    ///
    /// `nil` admits, and the caller carries on as if the policy did not exist. A refusal is one
    /// `.restoreFocus` (or `.focusNothing`) and **no state change at all** — which the signature says,
    /// taking `State` by value: the core's belief about focus never moved, so re-asserting it is the
    /// entire undo. Nothing reveals, no workspace switches, no cover goes up — which is the point, since
    /// the transition is exactly what the user did not want to watch.
    ///
    /// **Our own echo** is always admitted, in every mode, because the reducer wrote that focus
    /// optimistically when it emitted the effect, so refusing it would leave the core arguing with itself.
    /// Before the first `screensChanged` there is no geometry to judge against either, and no grounds to
    /// refuse is not a refusal.
    ///
    /// **Having nothing to restore to is not consent.** With no anchor — an empty workspace — the belief
    /// restored is focus on nothing, so the refusal is `.focusNothing`; admitting would switch the desktop
    /// to a workspace nobody asked for.
    ///
    /// The anchor is `tiledAnchor`'s and not `World.focusedWindow` alone, because this asks *where the
    /// user would be if this report had not arrived* and focus is only a proxy for that.
    private static func refuseSystemFocusEvent(_ s: State, _ id: WindowId,
                                               _ origin: FocusOrigin) -> [Effect]? {
        // `.respect` is redundant with `admitsSystemFocusEvent` and tested here anyway, so the default
        // policy pays nothing below. `metrics` is the witness that a placement has ever run — nothing can
        // be placed without it, and the first `screensChanged` places — so there is no record to judge a
        // boot-time report against, and no grounds to refuse is not a refusal.
        guard origin == .system, s.config.systemFocusEvents != .respect,
              s.metrics() != nil else { return nil }
        guard !admitsSystemFocusEvent(s, id) else { return nil }
        // Focus first when there is one — a float holds focus and has no column, so `tiledAnchor`
        // declines it, and it is still plainly what the user was looking at.
        guard let restore = s.world.focusedWindow ?? tiledAnchor(s) else {
            return s.monitors.focused.map { [.focusNothing($0)] } ?? []
        }
        // Already ours: nothing to undo, and the reveal is the promise that a focused window is one the
        // user can see. Never reached from another workspace, where focus is `nil` rather than stale.
        guard restore != id else { return nil }
        return [.restoreFocus(restore)]
    }

    /// Whether the policy lets a focus emira did not cause land on `id`.
    ///
    /// The ladder is monotone by construction rather than by three separate tests: `ignore` is
    /// `onScreen` minus the windows emira places, and `respect` admits without asking.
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

    /// Move focus because the pointer crossed into a window.
    ///
    /// Reduces into the same tail as `focus(Direction)` — reveal plus `.focus` — so the echo comes back
    /// marked `.ours` through `FocusIntent` and nothing new is needed on the way home. The termination
    /// argument is not here but in the shell: this fires on **pointer** motion only, so a window sliding
    /// under a stationary pointer changes nothing and a reveal cannot chase itself across the desktop.
    private static func handlePointerEntered(_ s: inout State, _ id: WindowId) -> [Effect] {
        guard s.config.focusFollowsMouse, s.world.focusedWindow != id,
              s.world.windows[id] != nil else { return [] }
        // **A cascade has no window that is somewhere distinct**: every tile is in one region with thin
        // exposed bands, so hovering would thrash focus across them. The guard is the reducer's — a
        // layout is per-workspace and moves under the pointer, so the shell keeps its motion monitor
        // installed and keeps reporting crossings, and the core drops them.
        guard !isCascade(s, holding: id) else { return [] }
        // **The pointer crossing onto another screen is the user moving to it** — otherwise focus lands
        // on the far screen while the acting monitor stays behind, and the window is read against the
        // wrong strip. Only onto a display already *showing* that strip: the pointer had to get there.
        if let home = s.workspaces.workspace(of: id), let owner = s.monitors.monitor(of: home),
           s.monitors.shown(on: owner) == home {
            s.monitors.focus(owner)
        }
        s.world.setFocus(id)
        // Off the strip — a float, a dialog, a sheet — there is no column to frame on and nothing to
        // scroll: the window is already exactly where its app put it.
        guard s.layout.columnIndex(ofWindow: id) != nil else { return [.focus(id)] }
        return scrollReveal(&s, to: id, center: s.config.centerFocusedColumn) + [.focus(id)]
    }

    /// A reconfiguration's answer to a focused window whose strip nobody is showing: the display that
    /// holds that strip shows it, and the acting monitor moves there — the same switch a Cmd-Tab onto
    /// another workspace gets, snapped via the empty before-geometry. `nil` when there is nothing to
    /// do, which is every ordinary report and leaves `reveal`'s bare snap as the whole response.
    private static func revealAcrossDisplays(_ s: inout State, _ focused: WindowId) -> [Effect]? {
        // No screen for a reveal to happen on, and `unattached` is the sole authority on what the
        // desktop shows while nothing is attached — a switch here would overwrite it.
        guard !s.monitors.ids.isEmpty else { return nil }
        guard let home = s.workspaces.workspace(of: focused),
              !s.monitors.shownWorkspaces.contains(home) else { return nil }
        return switchWorkspace(&s, to: home, focusing: focused, animatingFrom: [],
                               announcingFocus: false)
    }

    /// Reveal an externally-focused window (Cmd-Tab, a Dock click, an app raising itself), switching
    /// workspaces first if it lives on another one. Focus must be recorded *inside* the switch, which
    /// stores the outgoing workspace's remembered focus — setting `World.focusedWindow` to a window on
    /// another strip first would make that read `nil` and wipe it. No `.focus` effect is emitted, which
    /// makes a feedback loop unrepresentable.
    ///
    /// Both axes animate, and for one reason: a reveal is a move of the strip whoever asked for it. On one
    /// strip that is `scrollReveal`'s cover, and across two it is the *same* switch `focus-workspace`
    /// performs — handed the same before-geometry, since a span emira animates on demand cannot become a
    /// cut for arriving at it by Cmd-Tab. An app also hands key status to a survivor *before* it destroys
    /// the window it is closing, so a focus report is routinely the first half of a structural edit — and
    /// a transition is what the second half can ride.
    private static func revealAcrossWorkspaces(_ s: inout State, _ id: WindowId) -> [Effect] {
        if let home = s.workspaces.workspace(of: id), home != s.monitors.shown {
            // Read before `focused` moves, exactly as `handleFocusWorkspace` does: the geometry the
            // switch is about to stop being true, on the display that is going to do the switching.
            return switchWorkspace(&s, to: home, focusing: id,
                                   animatingFrom: snapshots(s, of: [host(s, home)]),
                                   announcingFocus: false)
        }
        s.world.setFocus(id)
        // Off the strip — a float, a dialog, a sheet — there is no column to frame on and nowhere to
        // scroll, so the placement pass is the whole answer.
        guard s.layout.columnIndex(ofWindow: id) != nil else {
            return reveal(&s, id, center: s.config.centerFocusedColumn)
        }
        return scrollReveal(&s, to: id, center: s.config.centerFocusedColumn)
    }

    /// Drop an in-flight transition before something rearranges the world it pictures — one caller, the
    /// snapped cross-workspace switch. `closeTransition` snaps the viewport to where the abandoned scroll
    /// would have come to rest, which is what the outgoing workspace then remembers.
    private static func abandonTransition(_ s: inout State) -> [Effect] {
        guard let monitor = s.monitors.focused, s.motion.isTransitioning(on: monitor) else { return [] }
        s.closeTransition(on: monitor)
        return [.endTransition(monitor)]
    }

    // Floating (leaving the strip on purpose)

    /// Float or tile the focused window. It is the *same* pair of paths a minimize and a restore take —
    /// a departure and an arrival — so the strip closes and opens ranks in motion, and this handler owns
    /// no geometry of its own.
    ///
    /// Two things are decided here. **The override is tri-state**, so `float off` on a dialog *tiles* it
    /// rather than merely clearing a flag back to a role that says float; without that, half the verb
    /// does nothing and there is no way to tile a window macOS classed as a panel. And **it is stored
    /// even when it agrees with the role**, because an AX subrole describes presentation rather than
    /// identity and does change under us (§10's full-screen Safari window reporting `AXDialog`) — the
    /// user's answer has to outrank a role that moves.
    ///
    /// A floated window keeps the frame it had. We stop placing it; we don't get an opinion about where
    /// it should sit instead.
    private static func handleFloat(_ s: inout State, _ toggle: Toggle) -> [Effect] {
        guard let focused = s.world.focusedWindow, s.world.windows[focused] != nil else { return [] }
        let current = s.world.isFloating(focused)
        guard toggle.resolved(current: current) != current else {
            // Nothing moves — but `float on` over a window the *taxonomy* floated is still an answer,
            // and until hoisting there was nowhere for it to land: a dialog already reads as floating,
            // so the verb did nothing at all. `World.isFloatedByChoice` is the reader that makes the
            // difference visible, and this is the only way to say it.
            //
            // One direction only. `float off` over a tiled window records nothing, because nothing
            // reads "explicitly tiled" differently from "tiled by role" — a role is read once, at
            // adoption, so it cannot move under a live window and there is no answer to outrank.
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
            // No `.focus`: it already holds focus, and re-asserting it is an AX set that can make an
            // app raise a *different* window forward.
            return arriveOnLayout(&s, focused, beside: beside, old: before, announcingFocus: false)
        }

        // Tiled → floating: a departure, like a minimize — except focus stays put, because the window is
        // still there. What moves instead is the strip memory, onto the place being vacated, so closing
        // the float later has somewhere to come back to. The viewport holds: no column reveals to nowhere.
        return departFromLayout(&s, focused) { $0.world.setFloating(focused, true) }
    }

    /// A click on a hoisted float's picture: `focus` and `raise` the real window, written ahead of the
    /// echo as every focus verb is, since an app need not post one. The shell holds the picture until
    /// the window server shows the window in front. Refused for a window no longer floating or there.
    private static func handleHoistClicked(_ s: inout State, _ id: WindowId) -> [Effect] {
        guard s.world.isFloatedByChoice(id), s.world.isOnScreen(id) else { return [] }
        let moved = s.world.focusedWindow != id
        s.world.setFocus(id)
        // A raise whether or not focus moves: an app can lift another window over the one holding its
        // keyboard, which is how a float can be buried while it is the focused window.
        if !moved { s.world.noteActivation(id) }
        return [.focus(id), .raise(id)]
    }

    /// The window server's answer to "what is over this float", where it disagrees with the order
    /// reconstructed from focus reports. Only the stacking half is written, and only on the side that is
    /// wrong: the float, when nothing emira placed is drawn over it; or the placed window that is.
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

    /// A click on a peek: focus its window and reveal its column, which is what a click on the window
    /// itself would have done — on whichever display the peek is, as a Dock click would. The reveal is
    /// the one a focus macOS moved gets, so the focus is ours to emit; nothing moved it for us.
    private static func handlePeekClicked(_ s: inout State, _ id: WindowId) -> [Effect] {
        guard s.peeks.contains(where: { $0.window == id }) else { return [] }
        return revealAcrossWorkspaces(&s, id) + [.focus(id)]
    }

    // Placement (the instant-correct core)

    /// Snap the viewport to reveal `id`'s column (centered, or minimally revealed per config) and re-place
    /// every window — the no-animation reveal: a display change, a config reload, a focus landing off the
    /// strip. The geometry changed under the strip with nothing travelling anywhere, so there is no motion
    /// to make. Reconciles first, so the strip accounts for every window before an offset is computed
    /// against it. A snap-path event arriving mid-scroll is redirected through `driveTransition`, so it
    /// cannot snap the viewport out from under a raised cover.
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

    // The animated scroll (the transition session)

    /// Reveal `id`'s column with a transition under a layered cover — the counterpart to `reveal`'s bare
    /// snap, and where every scroll of the strip goes: the focus commands, and the focus reports emira did
    /// not cause. An open transition is retargeted; no motion, or no cover to make (`transition = off`,
    /// which a missing Screen Recording grant forces), degrades to a snap-place; otherwise a fresh session
    /// is scoped to every window the viewport sweeps between start and end.
    private static func scrollReveal(_ s: inout State, to id: WindowId, center: Bool) -> [Effect] {
        guard let (monitor, metrics) = s.acting() else { return [] }
        let start = s.viewport.offset.current

        if s.motion.isTransitioning(on: monitor) {
            // **Asked at the destination**, not at a position the strip is only passing through — and a
            // column already framed there re-aims nothing. Every other aim in emira is itself a minimal
            // reveal, so re-deriving one from the live offset is idempotent; a magnetized rest is the
            // first that is not, and left alone each one would be undone a few milliseconds later by
            // the echo of the very focus its settle emitted.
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

        // No capture capability ⇒ no cover worth raising. Checked *before* the scope is computed.
        guard s.config.transitionMode.covers else {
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

    /// Open a transition on `monitor` aimed at `end` over `scope`, or redirect a running one there. The
    /// single place a session is opened or re-aimed; the caller owns the snap decisions. On a redirect
    /// the scope is widened, never replaced — a window the old destination swept is already mid-flight on
    /// the presentation plane and mid-teleport on the truth plane — and each newcomer owes a `capture`.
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

    /// Widen `monitor`'s open session to `scope`, ask for the stills the newcomers owe, and — behind a
    /// cover that is already up — re-teleport the reals at the destination. The tail every re-aim of a
    /// running session shares; the aim itself is the caller's, because a lift aims a viewport
    /// differently than a command does and a drained sample does not aim it at all.
    private static func growTransition(_ s: inout State, on monitor: MonitorId,
                                       scope: [WindowId]) -> [Effect] {
        let newcomers = s.motion.extendTransition(scope: scope, on: monitor)
        var effects: [Effect] = captures(s, newcomers, on: monitor)
        // Before the re-teleport, not after: a retarget can sweep in a window standing over a band
        // nothing was going to move across, and moving it first is the thing the fence exists to stop.
        effects += guardPins(&s, on: monitor)
        if s.motion.mayPlace(on: monitor) { effects += teleportBehindCover(&s, on: monitor) }
        return effects
    }

    /// Ask the window server to put this display's live pins on top, and note what they must be on top
    /// *of* — the second half of the teleport gate.
    ///
    /// **A window is at risk where it is *or* where the teleport is about to put it.** Both halves are
    /// needed and the second is the commoner: a column scrolling off the strip's near end is still in
    /// the clear area when the command lands, and only reaches the band once the reals move. Read at the
    /// aimed offset rather than through `placements()`, which answers at the *live* one until a cover is
    /// up — which is precisely the moment this has to decide.
    ///
    /// Empty on the ordinary desktop and on every scroll past a pin nothing reaches, which is what keeps
    /// the fence off the path of the commonest thing a keyboard user does. A pin the session is
    /// *drawing* is not live: its band is covered.
    private static func guardPins(_ s: inout State, on monitor: MonitorId) -> [Effect] {
        guard let metrics = s.metrics(of: monitor), !metrics.pins.isEmpty,
              let shown = s.monitors.shown(on: monitor),
              let scope = s.motion.transition(of: monitor)?.windows else { return [] }
        let drawn = Set(scope)
        let landing = s.workspaces[shown].targetFrames(
            scrollOffset: s.motion.offset(of: monitor).target, metrics: metrics)
        for pin in metrics.pinFrames where !drawn.contains(pin.window) {
            let over = scope.filter { id in
                id != pin.window
                    && (s.world.windows[id]?.frame.intersects(pin.frame) == true
                        || landing[id]?.intersects(pin.frame) == true)
            }
            guard !over.isEmpty else { continue }
            s.motion.requirePin(pin.window, over: over, on: monitor)
        }
        return askNextPin(&s, on: monitor)
    }

    /// The one place a `confirmFocus` is emitted — **one pin at a time**, since two focus requests in
    /// flight supersede each other on the shell's record and the second would drop the first's
    /// activation.
    private static func askNextPin(_ s: inout State, on monitor: MonitorId) -> [Effect] {
        // A pin released while its own confirmation was being taken has no band to ask about, and a
        // queue holding one nothing can answer would hold the teleport until `holdTimeout`. Answered
        // here instead, which is the same thing the shell does for a window the registry has lost.
        while let (next, over) = s.motion.nextPinToConfirm(on: monitor) {
            guard let side = s.world.pins[next]?.side,
                  let band = s.metrics(of: monitor)?.pinFrame(side) else {
                s.motion.confirmPin(next, on: monitor)
                continue
            }
            // The stacking record is written where the order is decided, not when the echo happens to
            // arrive: this activation and the one that pays the debt are two halves of one sequence,
            // and two apps' notifications have no order between them.
            s.world.noteActivation(next)
            return [.confirmFocus(next, over: over, within: band)]
        }
        return []
    }

    /// Aim `monitor`'s scroll at `end` — in motion under `smooth`, already arrived under `snap`, which is
    /// what puts a snapped cover's first blit at the finished geometry (`emitLayerFrames` reads
    /// `.current`). Both paths bump that display's `retargetGeneration`, so a redirect re-arms its hold
    /// timer under either.
    private static func aimViewport(_ s: inout State, at end: Double, on monitor: MonitorId) {
        if s.config.transitionMode.animates {
            s.motion.retargetViewport(to: end, on: monitor)
        } else {
            s.motion.snapViewport(to: end, on: monitor)
        }
    }

    /// Ask the capture plane for each of `ids`, naming the cover the pixels are for and carrying the size
    /// the world currently records — the one fact that decides whether a kept still may stand in for a
    /// fresh capture (`Effect.capture`).
    private static func captures(_ s: State, _ ids: [WindowId], on monitor: MonitorId) -> [Effect] {
        ids.map { .capture(monitor, $0, size: s.world.windows[$0]?.frame.size ?? .zero) }
    }

    /// What `monitor`'s next cover most likely scopes, at the sizes the world records: its glass and a
    /// shoulder column either side (`Effect.keepStills`). Named after every cover, because a head batch
    /// films a window at its size *before* the transition and one it resized would have no stand-in.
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
        return [.keepStills(monitor, kept)]
    }

    /// The offset that frames `id`'s column, from `offset` — centred, or the minimal reveal. `nil` for a
    /// window with no column. In one place so that "where would this come to rest" and "is it already
    /// there" cannot answer differently.
    private static func revealedOffset(_ s: State, of id: WindowId, from offset: Double,
                                       metrics: LayoutMetrics, center: Bool) -> Double? {
        s.layout.scrollOffsetToFrame(window: id, from: offset, metrics: metrics, center: center)
    }

    // The trackpad scroll (the strip under the hand)
    //
    // **A window cannot be moved at 120 Hz**, so a finger-driven scroll is not a new kind of motion —
    // it is the transition machinery with the spring replaced by a hand: cover up, layers slide every
    // frame, reals teleported once. The offset was already "one number with every frame derived from
    // it", and this takes it.
    //
    // The three events split the way the machinery does. The two edges are real events because they
    // open and close a session, and opening one is what starts the clock. Between them nothing is
    // dispatched per sample: the shell accumulates travel and drains it on the frame boundary, so the
    // stream writes one number per painted frame and emits no effect but a capture.

    /// How far a full sweep of the pad carries the strip, in screens — roughly the ratio macOS's own
    /// three-finger swipe uses. A constant rather than a key: it wants a hand on a trackpad before it
    /// earns config.
    static let trackpadGain: Double = 3

    /// `travel` normalized pad units as points of strip on `metrics`' display. Scaling by the **content
    /// area** rather than by a fixed points-per-unit gain is the same choice the width presets make: a
    /// full pad sweep moves the same amount of *strip you can see* on a laptop and on a 6K panel, so the
    /// gesture stays proportional to the thing it manipulates.
    ///
    /// **The one conversion the gesture has**, and the reason there is nowhere else for the direction
    /// to be applied: a distance and a velocity that disagreed about which way is forward would send a
    /// lift's projection off the wrong end of the strip. The event itself stays what the pad said —
    /// `+x` toward the right of the pad — because that is a fact about the hardware, and what a
    /// fraction of the pad *means* is the core's.
    private static func trackpadPoints(_ travel: Double, _ metrics: LayoutMetrics,
                                       _ direction: TrackpadScrollDirection) -> Double {
        travel * direction.sign * metrics.contentArea.width * trackpadGain
    }

    /// Three fingers committed to a horizontal swipe: latch the display and open the cover the drag runs
    /// under. Nothing has moved yet, so the scope is the sweep from the current offset to itself — one
    /// viewport plus a shoulder each side. The capture head overlaps the first ~100 ms of finger travel
    /// and nothing is lost by that: when the cover reaches the glass its first blit is wherever the
    /// fingers have got to, which is precisely what `snap` mode does today.
    private static func beginTrackpadScroll(_ s: inout State) -> [Effect] {
        // Off, or a hand already on it. Total in both orders, and the whole cost is one guard.
        guard s.config.trackpadScroll.isLive, case .idle = s.trackpadScroll else { return [] }
        // The cover is the presentation plane a 120 Hz scroll happens on. `applyEnvironment` clamps the
        // setting off without one, so this is the reducer declining to be a second opinion about it.
        guard s.config.transitionMode.covers else { return [] }
        // The strip the user is working on, not the one the cursor happens to sit over: the fingers are
        // not on a screen, and the focused monitor is the only thing that can answer.
        guard let (monitor, metrics) = s.acting() else { return [] }
        // Nothing on a cascade scrolls, so the hand has nothing to drive — and a cover raised over a
        // gesture that cannot move anything is exactly the "something surprising" an inert verb owes
        // not to do. The only branch the gesture path needs; the rest is the constant-`0` arithmetic.
        guard s.layout.kind == .strip else { return [] }
        let start = s.motion.offset(of: monitor).current
        let scope = s.layout.sweptWindowIds(from: start, to: start, metrics: metrics)
        // Nothing on screen to cover, so nothing to scroll — and a session with no capture to wait on
        // would never raise, with the hold deadline suspended under the hand and nothing to end it.
        guard !scope.isEmpty else { return [] }
        s.trackpadScroll = .dragging(monitor)
        return driveTransition(&s, on: monitor, to: start, scope: scope)
    }

    /// One drained sample: write the offset the hand has taken the strip to, and buy the stills for
    /// whatever that brought into view.
    ///
    /// **No teleport, and no aim.** The reals stay where the opening pass put them for the whole drag,
    /// hundreds of points from where the cover draws them — safe for the reason the phase machine
    /// already gives, that every exit owes a placement, and the lift is what pays. So a sample emits
    /// captures and nothing else; the tick behind it blits the number this wrote.
    private static func driveTrackpadScroll(_ s: inout State, by travel: Double) -> [Effect] {
        // A command mid-gesture already took the viewport and dropped the latch, so this is total.
        guard case .dragging(let monitor) = s.trackpadScroll,
              let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return [] }
        let strip = s.workspaces[shown]
        let start = s.motion.offset(of: monitor).current
        // The clamp is the whole of the end-of-strip behaviour. The strip's ends are hard everywhere
        // else in emira, and a rubber band would need an out-of-range regime plus a return spring for
        // no fact anyone needs.
        let points = trackpadPoints(travel, metrics, s.config.trackpadScrollDirection)
        let end = strip.clampScrollOffset(start + points, metrics: metrics)
        s.motion.driveViewport(to: end, on: monitor)
        // A column entering scope owes a capture, which is what the shoulder is the lookahead for: a
        // finger crossing a 600 pt column at even 3000 pt/s spends 200 ms in it against a ~10 ms
        // capture.
        let newcomers = s.motion.extendTransition(
            scope: strip.sweptWindowIds(from: start, to: end, metrics: metrics), on: monitor)
        return captures(s, newcomers, on: monitor)
    }

    /// The fingers lifted: project where the momentum was going, choose the rest, hand the offset back
    /// to a spring seeded with the hand's velocity, and pay for the whole travel in one batch.
    ///
    /// **A glide is not a new solver — it is a spring aimed at the one place it would have coasted to
    /// anyway.** A critically damped spring aimed exactly `v/ω` ahead decays as `e^(−ωt)` with no
    /// overshoot, so the throw distance is not a second tunable: it *is* `1/ω` of the configured spring.
    private static func endTrackpadScroll(_ s: inout State, velocity: Double) -> [Effect] {
        guard case .dragging(let monitor) = s.trackpadScroll else { return [] }
        // Dropped first, and it is what un-suspends this display's hold deadline: the aim below bumps
        // `retargetGeneration` for the first time this gesture, so the deadline arms fresh from the
        // moment the placement pass is actually issued — exactly the interval it was written to bound.
        s.trackpadScroll = .idle
        guard let metrics = s.metrics(of: monitor),
              let shown = s.monitors.shown(on: monitor) else { return [] }
        let strip = s.workspaces[shown]
        let start = s.motion.offset(of: monitor).current
        let speed = trackpadPoints(velocity, metrics, s.config.trackpadScrollDirection)

        // Under `snap` there is no motion to inherit the hand's momentum, so inventing a throw would be
        // the one thing that mode exists to refuse. Direct manipulation is not animation.
        let projected = s.config.transitionMode.animates
            ? start + speed / s.config.glideSpring.naturalFrequency
            : start

        let rest: Double
        let spring: SpringParams
        switch s.config.trackpadScroll {
        case .magnet:
            // The projection is used only to *choose*. The destination is a column exactly as
            // `focus left`'s is, so it travels under the scroll spring and arrives with the feel every
            // other column arrival has.
            rest = strip.magnetScrollOffset(nearest: projected, metrics: metrics,
                                            centered: s.config.centerFocusedColumn)
            spring = s.config.scrollSpring
        case .free, .off:
            rest = strip.clampScrollOffset(projected, metrics: metrics)
            spring = s.config.glideSpring
        }

        if s.config.transitionMode.animates {
            s.motion.glideViewport(to: rest, velocity: speed, under: spring, on: monitor)
        } else {
            s.motion.snapViewport(to: rest, on: monitor)
        }

        // The rest is known, so the whole remaining travel is extended and captured **in one batch** —
        // a flick costs one round of captures issued together rather than a trickle chasing the glide,
        // which is the property that makes inertia affordable. The teleport inside rides at
        // `offset.target` and arms the landing wait the close gate reads.
        var effects = growTransition(&s, on: monitor,
                                       scope: strip.sweptWindowIds(from: start, to: rest,
                                                                   metrics: metrics))
        effects += focusAfterTrackpadScroll(&s, on: monitor, restingAt: rest)
        return effects
    }

    /// Move focus to what the strip actually came to rest on, and only when it has to.
    ///
    /// The strip landing somewhere else with focus left behind breaks *"you are never focused on
    /// something you cannot see"* by the user's own hand, and leaves the next `focus left` yanking the
    /// strip back to a column they deliberately scrolled away from. So: **if the focused window's column
    /// is still on screen at the rest offset, focus does not move at all**; otherwise it goes to the
    /// topmost window of the column nearest the viewport's centre — topmost because that is what
    /// `handleFocus` already picks when crossing columns, and most-central because the leading edge can
    /// be a five-percent sliver of a column the user is not looking at.
    ///
    /// Read at the destination, never at the live offset the strip is only passing through.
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
        // No `.raise`: the horizontal branch of `handleFocus` does not emit one either, and the reveal
        // that follows does the stacking.
        return [.focus(window)]
    }

    // The animated resize (the strip's own geometry in motion)

    /// Cycle the focused column to its next preset width — the ladder, as against `grow`/`shrink`'s
    /// continuous knob.
    private static func handleCycleWidth(_ s: inout State) -> [Effect] {
        if let pinned = focusedPin(s) {
            return resizePin(&s, pinned) { pin, metrics, _ in
                (metrics.widthPresets.nextIndex(after: pin.widthPreset), nil)
            }
        }
        // Inert on a cascade — **after** the pin branch, because a pin is on no workspace at all and
        // its band still walks the same two rungs whatever the layout underneath is doing.
        guard s.layout.kind == .strip else { return [] }
        return resizeFocusedColumn(&s) { layout, column, metrics, from in
            // Also clears any `grow`/`shrink` override, putting the column back on the ladder. Rungs a
            // pin squeezes to the width the column already has are passed over: a press always shows.
            let next = metrics.widthPresets.nextIndex(after: column.widthPreset, unlike: from) {
                metrics.squeezed(metrics.widthExtent.resolve($0))
            }
            layout.setWidthPreset(next, ofColumn: column.id)
        }
    }

    /// Step the focused window to the next height preset inside its column.
    ///
    /// Unlike `cycleWidth` this animates **no new quantity**. A height change moves and resizes the
    /// windows of one column and touches nothing else on the strip — which is exactly the per-window
    /// *displacement* a structural edit already animates, because `Rect.delta` carries size as well as
    /// origin. So a window that only got shorter is a displacement whose origin term happens to be zero,
    /// and the third animated quantity absorbs a fourth for free.
    ///
    /// The whole column re-divides — the water-fill hands back what a pinned window gives up — so every
    /// window in it forgets what it last answered about its size. The user asked again; a bound learned
    /// against the old share would hold the column at the shape it is trying to leave.
    private static func handleCycleHeight(_ s: inout State) -> [Effect] {
        // Inert on a cascade: tile size is a function of `n` and there is no height stack to step.
        guard s.layout.kind == .strip else { return [] }
        guard s.metrics() != nil,
              let focused = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: focused) else { return [] }

        let windowIds = s.layout.columns[index].windowIds     // a copy; read before the mutation
        let old = actingSnapshot(s)

        s.workspaces.cycleHeight(of: focused, through: s.config.heightPresets)
        s.world.forgetCorrections(of: windowIds)

        // A cycle that resolves to the height it was already at displaces nobody, and
        // `finishStructuralEdit` is silent in exactly that case — the stored selection still moved, so
        // the next press acts at once. Same contract `resizeFocusedColumn` keeps for widths.
        return finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                    focused: focused, mover: focused, animatingFrom: old)
    }

    /// The narrowest an explicit `shrink` may leave a column — a backstop for apps that accept any size,
    /// not the real bound, which is whatever the app answers as a `SizeCorrection`. The number itself is
    /// `LayoutMetrics`', which clamps a pin against the same floor: one bound, under two names.
    public static let minimumColumnWidth: Double = LayoutMetrics.minimumColumnWidth

    /// Widen or narrow the focused column by an explicit delta — `grow`/`shrink`, the continuous
    /// alternative to `cycleWidth`'s ladder. The delta comes off the column's *resolved* width, not its
    /// stored intent: measuring from the intent opens a dead zone wherever an app refused to be as narrow
    /// as we asked. The clamp (content width, `minimumColumnWidth`) can stop a resize but never reverses
    /// one — each bound widens to the current width when the column is already outside it.
    ///
    /// Under `resizeDetent` the delta is cut short where the strip goes flush with a viewport edge
    /// (`Strip.resizeDetent`), and a press made *from* that notch takes the delta it asked for. The
    /// ladder is deliberately exempt: a preset is an exact intent, and ½ has to stay ½.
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
        // Inert on a cascade, for `cycle-width`'s reason and in its place: after the pin branch.
        guard s.layout.kind == .strip else { return [] }
        // The resting offset, to pair with the resting widths `layout` still holds: mid-flight the two
        // describe different strips, and the notch is a fact about the one being left.
        let offset = s.viewport.offset.target
        let detent = s.config.resizeDetent
        let centered = s.config.centerFocusedColumn
        return resizeFocusedColumn(&s) { layout, column, metrics, from in
            // Two widths, on the split a pin opens: a percentage is a share of the **nominal** area, so
            // `grow 10%` is the same step pinned or not, while the ceiling and the notch are about the
            // room actually left. Equal with nothing pinned, which is every other display.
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
            // Stored unsqueezed, so a squeezed column grown against the clear width keeps the width it
            // gets back on release — and in the unit the user typed: a percentage leaves a proportion.
            let width = metrics.unsqueezed(shown, keeping: layout.nominalWidth(of: column, metrics: metrics))
            let intent: PresetSize
            switch delta {
            case .percent: intent = metrics.widthExtent.proportion(of: width) ?? .fixed(width)
            case .points:  intent = .fixed(width)
            }
            layout.setWidthOverride(intent, ofColumn: column.id)
        }
    }

    /// Take the focused **window** to the strip's full width, and put it back. The strip's fullscreen,
    /// not macOS's: no native Space, just a column at 100% of the content area with its neighbours
    /// parked at slivers. A window rather than a column, so one with stackmates is expelled into a
    /// column of its own — the branch `move-window` and `consume-or-expel` make — and the `Fullscreen`
    /// record it carries is what puts it back.
    private static func handleFullscreen(_ s: inout State, _ toggle: Toggle) -> [Effect] {
        guard let metrics = s.metrics(),
              let focused = s.world.focusedWindow,
              let index = s.layout.columnIndex(ofWindow: focused) else { return [] }

        let column = s.layout.columns[index]      // a copy; never re-read after a mutation
        // `fullscreen on` over the strip's own rule is the user adopting it: nothing moves, because the
        // column is already full, but the record stops being the rule's and the next window opened
        // leaves it alone. Without this there is no way to say it about a window that is already full.
        if column.fullscreen?.origin == .solo, toggle.resolved(current: true) {
            var record = column.fullscreen ?? .plain
            record.origin = .asked
            s.layout.setFullscreen(record, ofColumn: column.id)
            return []
        }
        // Before anything is written: `fullscreen on` twice must not overwrite the record with the
        // arrangement fullscreen itself created.
        guard toggle.resolved(current: column.isFullscreen) != column.isFullscreen else { return [] }

        // **The one size-changing verb a cascade keeps**, and the gesture it wants most: zoom in on
        // this one. No expel — a cascade's slots hold one window each — and no anchor, since nothing
        // scrolls, so the record is `Fullscreen.plain` and the undo is un-shadowing it. The growth
        // rides the displacement every structural edit already animates.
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

    /// Fullscreen on. The anchor names the window's *current* column, the one certain to survive an
    /// expel, and is read at `viewportOffset.target` — a press landing mid-scroll remembers where that
    /// scroll is coming to rest.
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

    /// Fullscreen off. Each half of the record is applied only if its column is still on the strip;
    /// a half whose column has gone leaves the window where it is, or the strip revealing it the
    /// ordinary way. `ColumnId`s are never re-issued, so a surviving match is that column.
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

    /// The offset that puts `anchor`'s column back the same distance from the content area's left edge —
    /// or `nil` if that column has gone, which leaves the caller's ordinary reveal in charge. Clamped
    /// here and not by `reassertTruthPlane`, which the animated path never reaches: with what the distance
    /// was measured across now gone it asks to look past the strip's origin, and a scroll aimed there
    /// travels there.
    private static func restoredOffset(_ s: State, _ anchor: Fullscreen.Anchor?,
                                       _ metrics: LayoutMetrics) -> Double? {
        guard let anchor, let i = s.layout.columnIndex(withId: anchor.column) else { return nil }
        return s.layout.clampScrollOffset(s.layout.strip(metrics: metrics).leftEdge(of: i) - anchor.dx,
                                          metrics: metrics)
    }

    /// The shared body of every column resize: read the width being left, let `retarget` write the new
    /// width intent, then animate from one to the other. This animates a second quantity — the column's
    /// resolved width goes under a spring, and the presentation plane re-resolves the strip against it —
    /// and warrants a transition even when the viewport does not move, so the `end == start` guard is
    /// deliberately absent. The reals teleport to their final size behind the cover.
    ///
    /// - Parameter framedAt: an offset to come to rest at instead of the reveal the resize would compute —
    ///   an un-fullscreen whose window never left its column, restoring a remembered viewport.
    /// - Parameter retarget: given the layout, the focused column as it was, the metrics, and its current
    ///   resolved width, records the new intent. Called once, between the two reads.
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

        // Nothing to look at: a ladder whose every rung resolves alike, or a clamp that left the intent
        // where it was. The stored intent still moved, so a later press acts at once. `framedAt`
        // is skipped with it: a column reaching here at one width is already at 100%, and a content-width
        // column rests flush under both reveal and center, so its anchor is the offset it already has.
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
                || (s.config.transitionMode.covers && !scope.isEmpty) else {
            s.motion.snapViewport(to: end, on: monitor)
            return reassertTruthPlane(&s)
        }

        // Under `snap` the width is left out of `Motion` entirely, and an absent animator resolves to the
        // preset the layout now holds — the finished width, from the cover's first frame.
        if s.config.transitionMode.animates {
            s.motion.animateColumnWidth(column.id, from: fromWidth, to: toWidth,
                                        params: s.config.resizeSpring, on: monitor)
        }
        return driveTransition(&s, on: monitor, to: end, scope: scope)
    }

    /// Two scoped window sets merged and ordered bottom→top — **the cover's z-order, and the one place
    /// it is decided.** Across the whole set rather than one workspace, so a scope spanning two keeps
    /// every member — a switch's outgoing set is on a layout `layout` no longer projects — and in
    /// *placement* order, so the workspaces on screen sit under the parked ones sliding away.
    ///
    /// **Inside one workspace the order is the desktop's, not the layout's.** A `strip` never overlaps,
    /// so its layout order produces the same pixels and is taken verbatim; a `stack` cascades, and its
    /// run is ordered by `State.stackingOrder` — a **read** of the desktop's own order, never an
    /// assertion of one.
    ///
    /// **A cover scopes only what its display can draw** — `monitor`'s own workspaces, which are exactly
    /// what `emitLayerFrames` derives frames from. Anything outside them would be filmed for a cover that
    /// can only hide it, and would hold this session's landing wait on sets another screen is writing.
    /// `carrying` is the exception: a window handed across the desktop is drawn by the display it left,
    /// from the geometry of the one it reached.
    /// `including` is the other exception, and a different one: a pinned window is on no workspace at
    /// all, so the placement order has no answer for it. Appended, and the end of the list is the top of
    /// the cover's z-order — where a pin belongs.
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

    /// Teleport the real windows behind `monitor`'s newly-raised cover, *replacing* that session's
    /// scope-wide landing wait with the windows the pass actually moved. The pass itself is the whole
    /// desktop's — every display writes what its own phase entitles it to — but the wait it replaces is
    /// this one session's, and only scoped moves are waited on, park→park motion being invisible.
    private static func teleportBehindCover(_ s: inout State, on monitor: MonitorId) -> [Effect] {
        return placeTruthPlane(&s, replacingFor: monitor)
    }

    /// Blit one `setLayerFrame` per reconstruction layer on `monitor` this frame — that cover's stand-ins
    /// sliding to their *natural* (un-parked) positions at its current scroll offset, so a window
    /// scrolling off-view glides off the screen edge here while its real counterpart sits at a corner
    /// sliver. A pure read, in z-order, over the strips this display holds. Each frame is one derived
    /// rect plus three independent animated quantities: scroll offset, column widths (resize only),
    /// displacement (structural edit) — and, on a pinching cover, a scale and each layer's opacity.
    ///
    /// **A frame for every binding, always** — the invariant `Effect.extendCover` asserts. A scope is
    /// fixed when its session opens and ownership can move underneath it, so a binding this display has
    /// no geometry for is hidden, never skipped.
    private static func emitLayerFrames(_ s: State, on monitor: MonitorId) -> [Effect] {
        guard let metrics = s.metrics(of: monitor), let shown = s.monitors.shown(on: monitor),
              let session = s.motion.transition(of: monitor) else { return [] }
        var frames = s.workspaces.naturalFrames(shown: shown, among: s.monitors.owned(of: monitor),
                                                scrollOffset: s.motion.offset(of: monitor).current,
                                                metrics: metrics,
                                                widths: s.motion.currentColumnWidths)
        // A pin is on no strip, so the strips cannot place it, and it is on this screen all the same.
        // Only ever reached by one a session scoped, which is one whose own frame moved.
        for pin in metrics.pinFrames { frames[pin.window] = pin.frame }
        // A window handed to another display is still this cover's to draw: it is travelling *off* this
        // screen, and nothing here can say where to. Asked of the display that holds it now, in the same
        // global space and against the same shared displacement, so both covers draw the identical
        // journey and it reads as one window crossing rather than two cutting.
        for id in session.carried where frames[id] == nil {
            guard let home = s.monitors.monitor(of: s.workspaces.workspace(of: id) ?? shown),
                  let frame = naturalFrame(s, of: id, on: home,
                                           widths: s.motion.currentColumnWidths) else { continue }
            frames[id] = frame
        }
        // A cover still capturing has no layers to scale.
        guard let pinch = session.pinch, !session.bindings.isEmpty else {
            return session.bindings.map { binding in
                guard let frame = frames[binding.window] else { return .hideLayer(binding.layer) }
                return .setLayerFrame(binding.layer,
                                      frame.displaced(by: s.motion.displacement(of: binding.window)))
            }
        }
        // A pinch draws every workspace still present where it stands on screen — at its remembered
        // scroll, against this display, whichever display holds it now — and each at its presence. The
        // shell scales the whole strip; a mover keeps its displacement and is drawn whole.
        var standing: [WorkspaceName: [WindowId: Rect]] = [:]
        func frame(of id: WindowId, on home: WorkspaceName?) -> Rect? {
            guard let home, home != shown, pinch.presence(of: home) > 0 else { return frames[id] }
            if standing[home] == nil {
                standing[home] = s.workspaces[home].naturalFrames(
                    scrollOffset: s.workspaces[scrollOffsetOf: home], metrics: metrics,
                    widths: s.motion.currentColumnWidths)
            }
            return standing[home]?[id]
        }
        var effects: [Effect] = [.setCoverScale(monitor, pinch.scale.current)]
        for binding in session.bindings {
            let home = s.workspaces.workspace(of: binding.window)
            guard let rect = frame(of: binding.window, on: home) else {
                effects.append(.hideLayer(binding.layer))
                continue
            }
            let presence = pinch.movers.contains(binding.window) ? 1 : home.map(pinch.presence(of:)) ?? 1
            effects += [.setLayerFrame(binding.layer,
                                       rect.displaced(by: s.motion.displacement(of: binding.window))),
                        .setLayerOpacity(binding.layer, presence)]
        }
        return effects
    }

    /// Cross-fade `monitor`'s cover out iff its transition is fully done — cover raised, every scoped AX
    /// set landed, every animator *it* is waiting on settled. Snaps that viewport to its target so
    /// resting state matches the reveal.
    private static func maybeCloseTransition(_ s: inout State, on monitor: MonitorId,
                                             holding contents: MonitorContents) -> [Effect] {
        guard s.motion.isReadyToClose(on: monitor, holding: contents,
                                      hand: s.trackpadScroll) else { return [] }
        s.closeTransition(on: monitor)
        return [.endTransition(monitor)]
    }

    /// Try to close every open cover — what an untagged `axLanded` owes, since the window it names may
    /// have been the last one any number of sessions were waiting on.
    private static func closeSettledTransitions(_ s: inout State) -> [Effect] {
        var effects: [Effect] = []
        for monitor in s.motion.transitioningMonitors {
            effects += maybeCloseTransition(&s, on: monitor, holding: s.contents(of: monitor))
        }
        return effects
    }

    /// The window on the focused workspace a decision falls back to when focus is on nothing that has a
    /// column: whatever holds focus if it has one, else the last tiled window that did.
    ///
    /// **Focus on nothing is a legitimate resting state, not a gap** — an empty workspace focuses none,
    /// an unmanaged panel taking a keystroke focuses nothing, and every verb in the reducer reads that
    /// `nil` correctly and declines to act. What is *not* legitimate is a decision that needs a **place
    /// on the layout** being defeated by it, and two of them are: an arrival needs a column to sit by,
    /// and a refused focus report needs somewhere to put focus back. Both meet the same race — an app
    /// focuses a window before emira adopts it, so `focusChanged(nil)` lands just ahead of the event that
    /// wanted the answer. Without the fallback every ⌘N appends at the far end of the strip, and every
    /// report arriving behind a clear is admitted whatever `[focus] system-events` says.
    ///
    /// Constrained to the focused workspace both ways, because `lastTiledFocus` outlives its window
    /// being moved to another workspace: an anchor over there is not a place this workspace can act, and
    /// restoring focus to it would switch the desktop — the very thing the refusal exists to prevent.
    /// The focused window if this display holds it pinned — the guard the three width verbs share, so
    /// each branches on one reader rather than three spellings of the same question.
    private static func focusedPin(_ s: State) -> WindowId? {
        guard let focused = s.world.focusedWindow, let pin = s.world.pins[focused],
              pin.monitor == s.monitors.focused else { return nil }
        return focused
    }

    private static func tiledAnchor(_ s: State) -> WindowId? {
        for candidate in [s.world.focusedWindow, s.world.lastTiledFocus] {
            if let candidate, s.layout.columnIndex(ofWindow: candidate) != nil { return candidate }
        }
        return nil
    }

    /// The window an arrival opened out of — the scale and the app the relational rules read it against
    /// (`Rules.swift`). `World.lastFocus` rather than `tiledAnchor`: this wants a window on screen, not a
    /// place on the strip. Nothing at all for the launch scan, whose order is no window a user chose.
    ///
    /// **On screen is the whole of the constraint, so it is asked rather than assumed.** `lastFocus`
    /// outlives its window being minimized, `Cmd-H` hidden, or parked on a workspace the user has since
    /// left — and in each of those, dividing by its frame measures an arrival against something nobody
    /// can see. `isOnScreen` is exactly the line the widening was drawn for: it keeps the anchor
    /// `lastTiledFocus` was losing (a float is unplaced and in view) and drops those three, the last of
    /// which is the first window on a workspace switched to.
    private static func arrivalAnchor(_ s: State, of snapshot: WindowSnapshot) -> WindowArrival.Anchor? {
        guard !snapshot.wasAlreadyOpen, let id = s.world.lastFocus, s.world.isOnScreen(id),
              let anchor = s.world.windows[id] else { return nil }
        return WindowArrival.Anchor(bundleId: anchor.bundleId, frame: anchor.frame)
    }

    /// The layout's geometry as it stands right now, reconciled first — what an arrival is about to
    /// change. Empty with no display known, which is also the caller's signal that nothing can be placed.
    private static func strandedGeometry(_ s: inout State) -> [StructuralSnapshot] {
        return actingSnapshot(s)
    }

    /// A window joining the layout — opened, restored, or unhidden — with the arrangement opening for
    /// it in motion and the newcomer as `mover`. The mirror of `departFromLayout`, plus one thing a
    /// departure does not need: an arriving window has no place in the old geometry, so
    /// `StructuralSnapshot.including` gives it the frame its app opened it at.
    ///
    /// - Parameter width: a config rule's `width` for the column this window opens.
    /// - Parameter keepingWidth: the launch scan's arrival — the column takes the width the window
    ///   already has rather than the ladder's first rung.
    /// - Parameter announcingFocus: whether to emit `.focus`. `false` when the window already holds it
    ///   (`float off`), where asking again is a redundant AX set that can make an app raise.
    /// - Parameter framingFocus: frame the viewport on whatever holds focus, not on the newcomer.
    private static func arriveOnLayout(_ s: inout State, _ id: WindowId, beside anchor: WindowId?,
                                      old: [StructuralSnapshot], width: PresetSize? = nil,
                                      keepingWidth: Bool = false,
                                      announcingFocus: Bool = true,
                                      framingFocus: Bool = false) -> [Effect] {
        s.reconcileTiling(insertingAfter: anchor)
        let announce: [Effect] = announcingFocus ? [.focus(id)] : []
        // A window that didn't join a column has nothing to animate; ordinary placement still runs.
        guard s.layout.columnIndex(ofWindow: id) != nil else { return reassertTruthPlane(&s) + announce }
        // Before the geometry below is read, so an adopted window travels to its place on the strip
        // rather than also resizing on the way.
        seedWidth(&s, id, to: width, keepingExisting: keepingWidth)
        // After the seed and not before it: a seed chooses the rung, and the rule shadows whatever rung
        // the column ended up on. Reversed, `setWidthOverride` would clear the shadow and every seeded
        // column would be exempt — which is a statement about the width stack, not about arriving.
        s.applySoloFullscreen(on: s.monitors.shown)

        let opened = s.world.windows[id]?.frame
        let seeded = opened.map { frame in old.map { $0.including(id, at: frame) } } ?? old
        let edit = LayoutEdit(moved: true, destroyedColumn: nil)
        return finishStructuralEdit(&s, edit, focused: framingFocus ? s.world.focusedWindow : id,
                                    mover: id, animatingFrom: seeded) + announce
    }

    /// A window back from the Dock or ⌘H, put back where it stood (`Workspaces.awayPlaces`).
    /// Out of view, the desktop follows it only if it is the window the user is in or `focusing` makes it
    /// so — `false` for ⌘H undone, whose app's focus report decides, in whichever order the two arrive.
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

    /// Give a just-adopted column the width it should start at. Two sources, and the explicit one
    /// wins: a config rule is what the user asked for, while `keepingExisting` infers a width from
    /// whatever happened to be on screen when emira launched.
    ///
    /// Both are `widthOverride`s, so the first `cycle-width` clears either and the column rejoins the
    /// ladder — a rule decides where a window *starts*, the same promise it makes about workspaces.
    private static func seedWidth(_ s: inout State, _ id: WindowId, to width: PresetSize?,
                                  keepingExisting: Bool) {
        if let width {
            guard let index = s.layout.columnIndex(ofWindow: id) else { return }
            s.layout.setWidthOverride(width, ofColumn: s.layout.columns[index].id)
        } else if keepingExisting {
            keepExistingWidth(&s, id)
        }
    }

    /// A window whose arrival a rule sends to another workspace. Deliberately *not* `arriveOnLayout`'s
    /// path: the window never joins the strip the viewport is looking at, so there is no gap for the
    /// columns to open around and nothing on screen that moves. It goes straight to its place on a
    /// parked strip, which is a placement like any other.
    ///
    /// **Focus is the one thing the two arrivals disagree about, and `wasAlreadyOpen` is the whole
    /// rule.** The launch scan is emira sorting a desktop nobody just asked it to sort, so a boot
    /// adoption is silent — the alternative walks the user through six workspaces on the way to their
    /// first keystroke. A window opened *now* is one the user opened, and following it there is the
    /// same thing `focusChanged` already does for a Dock click on an app living elsewhere.
    private static func arriveOnWorkspace(_ s: inout State, _ snapshot: WindowSnapshot,
                                          at destination: WorkspaceName,
                                          width: PresetSize? = nil) -> [Effect] {
        // `Workspaces.reconcile` admits every newcomer to the *focused* strip, so an assignment is the
        // move `move-to-workspace` performs, from a column this window has held for one statement. It
        // is long enough to be given a width, which `move` then carries across.
        s.reconcileTiling()
        seedWidth(&s, snapshot.id, to: width, keepingExisting: snapshot.wasAlreadyOpen)
        s.move(window: snapshot.id, to: destination,
               insertingAfter: s.workspaces[lastFocusOf: destination])
        // The destination alone: the strip in view held this window for one statement and is back to
        // the population it had, so a pass over it would re-seed a width the user has since chosen.
        s.applySoloFullscreen(on: destination)

        guard !snapshot.wasAlreadyOpen else { return reassertTruthPlane(&s) }
        // Focus is set *inside* the switch, never before it: `switchWorkspace` reads the current focus
        // to record what the outgoing workspace should return to, and a window on another strip reads
        // as nothing and wipes it.
        return switchWorkspace(&s, to: destination, focusing: snapshot.id, animatingFrom: [])
    }

    /// Seed a just-adopted column with the width its window already has, instead of the ladder's first
    /// rung — the launch scan's case only, since emira keeps no layout across restarts. A `widthOverride`,
    /// so `cycle-width` clears it; clamped to the working width and stored as a proportion so the clamp
    /// survives a display change. No readable width falls back to the preset.
    private static func keepExistingWidth(_ s: inout State, _ id: WindowId) {
        guard let metrics = s.metrics(), metrics.nominalArea.width > 0,
              let index = s.layout.columnIndex(ofWindow: id),
              let width = s.world.windows[id]?.frame.width, width > 0 else { return }
        // `proportion(of:)`, the inverse `resolve` is stated beside, so the window is asked for its own
        // width back rather than one the gap term moved.
        let fitted = Swift.min(width, metrics.nominalArea.width)
        s.layout.setWidthOverride(metrics.widthExtent.proportion(of: fitted) ?? .fixed(fitted),
                                  ofColumn: s.layout.columns[index].id)
    }

    /// Where focus lands when the window holding it leaves the strip: a surviving stackmate in the same
    /// column, else whichever column now occupies the departed one's place, else `recent` — the top of
    /// the focus stack — and only then `anchor`, the last place focus held on this strip.
    ///
    /// The first two clauses are positional, and a window with no place has neither a column nor an
    /// index, so the rest is the whole of a float's answer.
    /// `leaving` are passed over, and a column holding nothing else for the nearest beyond it, rightward.
    private static func successor(_ layout: Layout, column: ColumnId?, at index: Int?,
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

    /// A window leaving the layout — closed, minimized, or hidden — with the survivors closing ranks in
    /// motion. A structural edit with `move-window`'s shape, minus a `mover`: the window that would ride
    /// on top has left. Snaps where `finishStructuralEdit` snaps, plus for a window never tiled and
    /// for a workspace left empty.
    ///
    /// - Parameter app: an app whose windows focus is not handed to, since they are leaving with this one.
    /// - Parameter leave: performs the removal. A closure so the before/after pair cannot come apart — the
    ///   snapshot must be taken while the window is still tiled, and the reconcile afterwards is
    ///   what turns "gone from `World`" into "gone from `Layout`".
    private static func departFromLayout(_ s: inout State, _ id: WindowId,
                                        passingOver app: String? = nil,
                                        _ leave: (inout State) -> Void) -> [Effect] {
        // All three read *before* the removal: the column's id, to tell afterwards whether it died; its
        // index, so focus can land where the window was; and the geometry we are leaving.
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

        // Focus may have gone with it. Choose the successor *before* framing the strip, since that is
        // what the viewport aims at, and take the neighbour — the front of the strip would scroll home.
        var refocus: [Effect] = []
        if let next = successor(s.layout, column: column, at: index,
                                recent: s.world.lastFocusedOnScreen(on: s.monitors.focused),
                                anchor: tiledAnchor(s),
                                passingOver: app.map { Set(s.world.windowIds(inApp: $0)) } ?? []) {
            if s.world.focusedWindow == nil {
                s.world.setFocus(next)
                refocus = [.focus(next)]
            } else if s.world.lastTiledFocus == nil {
                // Focus left the layout *with* the window — a float stays focused, so `setFocus` would
                // be a lie. The memory moves instead, and this is the only moment the vacated place is known.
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
    // A drag is adopted rather than reverted, and knowing the user's hand was on the window is the
    // whole of what makes that safe: AX reports a resize identically whoever asked for it, and our own
    // placements provoke one every time. `Drag` is that knowledge; these two are what it is for.
    //
    // Adoption is on **release**, not live. The truth plane is the app's main thread, so a strip
    // re-tiling under every intermediate frame would trade writes with the drag at whatever rate the
    // slowest app in the column allows — and none of it can be masked, since a cover over the window
    // the user is dragging would hide the one thing they are looking at.

    /// The shortest a drag may leave a window — a backstop for apps that accept any size, exactly as
    /// `minimumColumnWidth` is on the other axis, and not the real bound. That one is whatever the app
    /// answers, which arrives as a `SizeCorrection` and is honoured by the column's water-fill.
    public static let minimumWindowHeight: Double = 80

    /// Whether a frame report is a window moving under the user's hand — the one interval in which it
    /// is intent rather than an app answering back.
    ///
    /// Three conditions, each excluding a different impostor. **A button is down**, which excludes our
    /// own writes echoing back and an app resizing itself. **Nothing has moved under this press yet**,
    /// which excludes the stackmates a placement pass shifts mid-drag: a clamp reported by one of those
    /// is the app answering, not a second drag. And the window **actually moved** — the reducer writes
    /// its target into `World` optimistically, so a report matching what we already hold says nothing.
    private static func driftedUnderHand(_ s: State, _ id: WindowId, _ frame: Rect) -> Bool {
        guard s.drag.isArmed, s.world.isOnScreen(id),
              let known = s.world.windows[id]?.frame else { return false }
        return !approximatelyEqual(known, frame)
    }

    /// Whether a window that placed itself is left there: it is off the strip, or its app already refused
    /// the frame the strip would write. `windowSelfPlaced` writes nothing for it, and the veil recuts.
    private static func standsWhereItPlacedItself(_ s: State, _ id: WindowId) -> Bool {
        !s.world.participatesInTiling(id) || alreadyRefused(s, id)
    }

    /// Whether the frame this window would be asked for again is the one its app already declined —
    /// the rule `handleParkCorrected` keeps, for the other refusal an app can make.
    private static func alreadyRefused(_ s: State, _ id: WindowId) -> Bool {
        guard let refused = s.world.refusedFrames[id],
              let target = s.workspaces.targetFrames(s.placements())[id] else { return false }
        return approximatelyEqual(refused, target)
    }

    /// Adopt the size a drag left the subject at as the layout's own intent — the column's width, the
    /// window's height, or both.
    ///
    /// **Silent for a drag that only moved the window.** Dragging a tiled window somewhere else on its
    /// own display is a different feature (it would have to mean *insert here*, with a drop target and an
    /// ordering), and until it exists, taking the window back is the honest answer.
    ///
    /// The observed size is taken as the intent directly rather than as a delta on the target: the user
    /// drew a rectangle, and asking the layout for that rectangle is exactly what they asked. It also
    /// makes the arithmetic total over a window that was already refusing its target size.
    ///
    /// **A pin branches first and everything below is the strip's.** A column and a band are the two
    /// containers a width intent can go in, and a pin is on no strip.
    private static func adoptDraggedSize(_ s: inout State) {
        guard s.config.interactiveResize, let id = s.drag.subject,
              let observed = s.world.windows[id]?.frame else { return }
        if s.world.isPinned(id) { return adoptPinnedWidth(&s, id, observed) }

        // A cascade has no rung to write a drawn size to, so the next placement pass takes the window
        // back — which is what a *move* drag already gets, on the other axis.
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

        // The user asked again, so ask the apps again — a window's limits usually depend on what it is
        // currently showing. The same cache invalidation every explicit resize verb performs.
        s.world.forgetCorrections(of: column.windowIds)

        // A drag of the **left** edge nails the column's right edge instead. The strip accumulates
        // left-to-right, so a column grows rightward whichever edge you pull; letting the viewport take
        // the difference is what puts the moving edge back under the pointer, and it costs nothing —
        // the offset is already the one authority on where the strip is looked at.
        guard grewWide, !approximatelyEqualScalar(observed.minX, target.minX),
              let corrected = s.metrics(of: monitor),
              let to = s.workspaces[name].resolvedWidth(ofColumn: column.id, metrics: corrected)
        else { return }
        s.motion.snapViewport(to: s.motion.offset(of: monitor).current + (to - from), on: monitor)
    }

    /// Whether the hand carried the window rather than resizing it: a resize holds an edge, or a corner,
    /// and moves nothing else. A size that came with the window moving is the system's — macOS fits a
    /// window put down on a smaller display to that display — and no rectangle anybody drew.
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

    /// A tiled window put down on another display goes to it, as `move-to-monitor-and-focus` sends it,
    /// travelling from where the hand left it: the drop names a display, which is all that verb needs.
    /// `nil` for every other drop, which the layout answers as it always has.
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

    /// Pin the dragged column to the width its window was left at. A `widthOverride` exactly as
    /// `grow`/`shrink` write, so the first `cycle-width` afterwards puts the column back on the ladder —
    /// and clamped the same way, which can stop the adoption short but never reverse it.
    ///
    /// **Recorded as a proportion of the viewport it was drawn against**: the same rectangle on another
    /// display is the same share of it. The clamp lands a drag at or past the edge exactly on the content
    /// width, so full-width is `.proportion(1.0)`.
    ///
    /// One width for the whole column, since that is what a column is. A stackmate that will not be
    /// that wide needs nothing here: `Layout.resolvedWidth` already holds the column at the widest
    /// width its windows can actually achieve.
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

    /// Pin the dragged band to the width its window was left at — `adoptWidth` over a `PinPlacement`,
    /// which carries the same two rungs a column does, preset kept beneath override so the next
    /// `cycle-width` puts the band back on the ladder.
    ///
    /// **Width only**: a pin is full height by construction, so a drawn height has no rung to be written
    /// to. **No viewport compensation**: a band is nailed to the display's own edge, so the edge under
    /// the hand is already where the hand left it.
    private static func adoptPinnedWidth(_ s: inout State, _ id: WindowId, _ observed: Rect) {
        guard let pin = s.world.pins[id], let metrics = s.metrics(of: pin.monitor),
              let from = metrics.pinWidth(pin.side),
              !approximatelyEqualScalar(observed.width, from) else { return }
        // The floor `grow` and `shrink` hold a band to, relaxed to the width it already has: a clamp
        // that stops an adoption short but never reverses it. The ceiling is `pinWidth`'s, on every read.
        let width = Swift.max(observed.width, Swift.min(minimumColumnWidth, from))
        s.world.setPinWidth(id, preset: pin.widthPreset,
                            override: metrics.widthExtent.proportion(of: width) ?? .fixed(width))
        // The user asked again, so ask the app again — the invalidation every resize verb performs.
        s.world.forgetCorrections(of: [id])
    }

    /// Pin the dragged window to the height it was left at, and give the column somebody to take the
    /// difference from.
    ///
    /// **The neighbour on the dragged edge goes back to auto**, which is what makes this a divider drag
    /// rather than a window that grows into its stackmates: an auto window shares the column's leftover
    /// height, so pinning one window is already an instruction to the rest. Without it a column whose
    /// windows are every one of them pinned has nothing to absorb the change and over-subscribes its own
    /// height, and repeated drags walk the last window off the bottom of the screen.
    ///
    /// Losing the neighbour's stored height is the point rather than a cost: what the user just drew is
    /// where that divider goes, and the height it displaces is the thing being replaced.
    ///
    /// **Recorded as a proportion of the column box**, for the reason `adoptWidth` records one. The auto
    /// rung already re-divides the leftover, so this is the only rung that did not follow the display,
    /// and a whole stack keeps its shares across one once it does.
    private static func adoptHeight(_ s: inout State, _ observed: Rect, _ target: Rect,
                                    _ id: WindowId, _ column: ColumnLayout,
                                    _ metrics: LayoutMetrics, on name: WorkspaceName) {
        let stack = column.windowIds
        // Which edge moved names the divider, and so the neighbour: a top-edge drag is the window
        // above, a bottom-edge drag the one below. A window at either end of the stack has neither, and
        // the clamp below is what keeps that from overflowing the column.
        let above = !approximatelyEqualScalar(observed.minY, target.minY)
        if let row = stack.firstIndex(of: id) {
            let next = above ? row - 1 : row + 1
            if stack.indices.contains(next) { s.workspaces.clearHeightIntent(of: stack[next]) }
        }
        // Every other window in the stack keeps at least the backstop, so no drag can subscribe the
        // column past its own height. Their *real* floors are larger and unknown until asked; those
        // come back as corrections and the water-fill honours them.
        let others = Double(stack.count - 1)
        let room = metrics.contentArea.height - others * (metrics.windowGap + minimumWindowHeight)
        let height = Swift.min(Swift.max(observed.height, minimumWindowHeight),
                               Swift.max(room, minimumWindowHeight))
        s.workspaces.setHeightOverride(metrics.heightExtent.proportion(of: height) ?? .fixed(height),
                                       of: id)
    }

    // Windows that refuse the size we ask for

    /// Fold a tiled landing that came back a different size than we asked for: record the truth, remember
    /// the answer, re-place. The guards below decline to learn from a stale report and from position-only
    /// drift; staleness is compared on *size* alone, since a resting display writes at its viewport's
    /// `current` and a covered one at its `target`. Keying the record on the question makes it
    /// self-invalidating.
    ///
    /// **Everything here is asked of the display holding the window, not the acting one**: a window that
    /// answered back is placed by the screen it is on, whichever screen the user is working from.
    private static func handlePlacementCorrected(_ s: inout State, _ id: WindowId,
                                                 requested: Rect, actual: Rect) -> [Effect] {
        s.world.updateFrame(id, to: actual)          // truth first, exactly as `windowFrameChanged` does

        // The app took the size and not the place. A position teaches the geometry nothing — there is no
        // bound to record and re-placing asks the identical question — so this is where that answer is
        // written down instead, and `windowSelfPlaced` is what reads it.
        if approximatelyEqualSize(actual.size, requested.size) {
            s.world.noteRefusedFrame(id, requested)
            return []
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
        // that changes width between two frames jumps. Put the change under the resize spring instead.
        if s.motion.isTransitioning(on: monitor), !approximatelyEqualScalar(before, after) {
            s.motion.animateColumnWidth(column.id, from: before, to: after,
                                        params: s.config.resizeSpring, on: monitor)
            // Re-aim too: scroll targets derive from the column widths this just changed, so a session
            // keeping its old destination comes to rest past the strip's end, showing phantom desktop.
            return reaimViewport(&s, on: monitor, corrected)
        }

        return reassertTruthPlane(&s)
    }

    // Windows that refuse the nub we park them behind

    /// Fold a park that landed showing more of its window than the slot asked for: record the truth,
    /// remember the chrome, re-place. macOS honours a park slot only as far as the app will go, and a
    /// window whose title bar carries a toolbar keeps more of itself on screen than a bare 40 pt nub —
    /// so without this the same slot is re-asked on every placement pass for the life of the window.
    ///
    /// What is learned is the **chrome**, not the frame: a floor is a fact about the window, so it
    /// survives the ordinal run renumbering, which happens whenever a column opens or closes. The size
    /// half of the answer is still discarded (`Effect.park`) — an app refuses a resize at a sliver that
    /// it accepts back in view, and recording that would freeze the column at its parked width.
    private static func handleParkCorrected(_ s: inout State, _ id: WindowId,
                                            requested: Rect, actual: Rect) -> [Effect] {
        s.world.updateFrame(id, to: actual)          // truth first, exactly as `windowFrameChanged` does

        // An answer about the nub, or a window that isn't at our corner at all? A park writes the slot's
        // left edge as well, so an app that also moved itself horizontally is refusing to park rather
        // than stating a floor, and has nothing to teach a lot that only allocates chrome.
        guard let name = s.workspaces.workspace(of: id),
              let monitor = s.monitors.monitor(of: name), let metrics = s.metrics(of: monitor),
              approximatelyEqualScalar(actual.minX, requested.minX),
              actual.minY < requested.minY - Tolerance.placement
        else { return [] }

        // Measured against the lot's own bottom edge, which is the desktop's parking corner rather
        // than this window's display.
        let chrome = metrics.parkingLot.frame.maxY - actual.minY
        // Nothing new: the floor is already recorded and the slot it produced was refused anyway. Placing
        // again would ask the identical question, so stop here rather than trade writes with the app.
        if let known = s.world.parkFloors[id], approximatelyEqualScalar(known, chrome) { return [] }
        s.world.noteParkFloor(id, chrome: chrome)
        return reassertTruthPlane(&s)
    }

    /// Carry a learned *height* across a raised cover, for the reason the width branch below it exists:
    /// the layers re-derive their frames from the layout every tick, so a column that re-divides between
    /// two frames jumps. This is the third animated quantity rather than the second, and correctly so —
    /// a height answer re-runs the water-fill, and before and after are two different divisions of the
    /// column with no single number to interpolate, exactly like a structural edit. So what springs is
    /// each window's *displacement* from where the column now says it belongs, decaying to zero.
    ///
    /// Vertical components only: `x`/`width` belong to the column-width animator, and the two must not
    /// both have an opinion about one number. Idle (no session open) there is nothing to smooth — the
    /// placement snaps, as every uncovered placement does.
    private static func springHeightChange(_ s: inout State, on name: WorkspaceName,
                                           _ column: ColumnLayout,
                                           from stackedBefore: [WindowId: Rect],
                                           to corrected: LayoutMetrics, monitor: MonitorId) {
        guard s.motion.isTransitioning(on: monitor) else { return }
        let stackedAfter = s.workspaces[name].naturalFrames(scrollOffset: 0, metrics: corrected)
        for window in column.windowIds {
            guard let was = stackedBefore[window], let now = stackedAfter[window] else { continue }
            let delta = Rect(x: 0, y: was.minY - now.minY, width: 0, height: was.height - now.height)
            guard delta != .zero else { continue }
            s.motion.displaceWindow(window, by: delta, params: s.config.resizeSpring, on: monitor)
        }
    }

    /// Re-derive where `monitor`'s open transition is travelling to, after something changed the geometry
    /// its destination came from — `resizeFocusedColumn`'s opening arithmetic, applied again when the
    /// answer changes what the resize meant.
    ///
    /// The strip is that display's own, and framing on the focused window is only meaningful while focus
    /// is on it — a correction arriving for a window on another screen has no column here to frame on,
    /// so the destination stands and only the truth plane is re-asserted against it.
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

    /// Whether a window needs no set: it is already at its target, or it is at the answer we know it gives
    /// to the question the layout is asking, and in the right place. The second clause covers the
    /// direction geometry ignores — a terminal quantizing its width 8 pt *down* leaves a gap, not an
    /// overlap, so the column never widens for it and every placement would re-issue a known-answer set.
    private static func isAlreadyPlaced(_ world: World, _ id: WindowId,
                                        at target: Rect, question: Size?) -> Bool {
        // A frame we have been told is a guess is not evidence of anything (`World.unverified`).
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

    /// Re-place every managed window the truth plane currently answers for — the one entry point, since
    /// a re-place is asked for by events that arrive on their own schedule.
    ///
    /// The four phases still decide everything, but **per display** rather than for the desktop: an idle
    /// screen's windows are written where its viewport rests, a covered one's at the scroll's end its
    /// cover is travelling to, and a screen mid-capture or mid-raise writes nothing at all, because
    /// there is nothing on its glass to hide a write and its own teleport will read whatever this would
    /// have written. `placements()` carries the first two; `writeTruthPlane` holds back the third.
    private static func reassertTruthPlane(_ s: inout State) -> [Effect] {
        s.reconcileTiling()
        clampRestingViewports(&s)
        return placeTruthPlane(&s)
    }

    /// Bring every **resting** viewport back inside a strip that may have shrunk — closing a column left
    /// of the viewport, minimizing one, narrowing the presets. A display mid-transition is left alone:
    /// its offset belongs to the spring, and `reassertTruthPlane` is not what tears a session down.
    ///
    /// Not when centering: a column in the middle at the strip's end *means* showing space past it.
    private static func clampRestingViewports(_ s: inout State) {
        guard !s.config.centerFocusedColumn else { return }
        for id in s.monitors.ids where !s.motion.isTransitioning(on: id) {
            guard let metrics = s.metrics(of: id), let shown = s.monitors.shown(on: id) else { continue }
            let live = s.motion.offset(of: id).current
            let clamped = s.workspaces[shown].clampScrollOffset(live, metrics: metrics)
            if !approximatelyEqualScalar(clamped, live) { s.motion.snapViewport(to: clamped, on: id) }
        }
    }

    /// One placement pass over the whole desktop, and every open landing wait re-armed from what it
    /// moved. A window a covered session scoped is waited on wherever the pass moved it, which is what
    /// keeps the close gate honest when two covers are up over one window.
    ///
    /// - Parameter replacingFor: the display whose cover has just reached the glass, whose scope-wide
    ///   wait this pass *replaces*. Every other wait only grows — earlier sets may be in flight, and a
    ///   re-teleport that moves nothing must not free them.
    private static func placeTruthPlane(_ s: inout State, replacingFor: MonitorId? = nil) -> [Effect] {
        let write = writeTruthPlane(&s)
        for monitor in s.motion.coveredMonitors {
            guard let scope = s.motion.transition(of: monitor)?.windows else { continue }
            let scoped = Set(scope)
            s.motion.armLandings(write.moved.filter(scoped.contains),
                                 replacing: monitor == replacingFor, on: monitor)
        }
        return write.effects
    }

    /// Write the truth plane: the `setFrame`/`park` sets that bring every managed window to the frame it
    /// has under `State.placements()`, and the record of which of them that put on the glass. A window
    /// whose column overlaps its display's viewport is `setFrame`d to its tiled frame; one scrolled
    /// off-view is `park`ed at its sliver slot in the desktop's lot. Only windows that need to move
    /// are emitted, diffed within a sub-pixel tolerance, and they are what `moved` returns. `World`
    /// frames are updated optimistically — a failure comes back as `axFailed` — which keeps a repeated
    /// idle event from re-emitting forever.
    ///
    /// **D8's gate lives here**: a real window may move only when the cover is up on every display it is
    /// visible on before *or* after the move. A workspace lives on one display, so that is the display
    /// holding it — and a display still capturing or raising is *held*, its windows skipped entirely,
    /// exactly as the whole desktop used to be.
    ///
    /// The reducer's **only** `setFrame`/`park`, which is what entitles it to call `notePlaced` — a second
    /// place that moved a real window would make `World.placedOnScreen` a lie by omission. The record is
    /// the `setFrame`-vs-`park` switch itself rather than the offset behind it, because a reader asking
    /// "can the user see this window" would otherwise have to re-derive that switch against a *live*
    /// layout, and the two inputs come apart: a structural edit in a capture head restructures the strip
    /// with no real window moving. A held display contributes what it was already showing, so the record
    /// stays the whole desktop's while the writes are only what the gate allows.
    private static func writeTruthPlane(_ s: inout State) -> (effects: [Effect], moved: [WindowId]) {
        let placements = s.placements()
        let frames = s.workspaces.targetFrames(placements)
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
                // Nothing has moved on this display and nothing may — its cover is not on the glass, or
                // it is and a pin has yet to come to the top of the band that cover is leaving clear.
                // Either way its share of the record is the one the last completed pass made.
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
        // …and the pins, which the walk above cannot reach: a pinned window is on no strip, so no
        // placement names it, and it is on the screen in every phase, so the record has to. Held back by
        // the same gate — a display mid-capture writes nothing — while still contributing its share of
        // what the user can see.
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
        // Every managed window was just answered for, including the ones already standing correctly, so
        // this describes the whole desktop rather than the subset that needed a set.
        s.world.notePlaced(onScreen: visible, parked: parked, peeking: peeking)
        return (effects, moved)
    }

    /// Frames within `Tolerance.placement` on every edge are "already there" — a placement no-op, and
    /// the same threshold the executor reports a landing against.
    private static func approximatelyEqual(_ a: Rect, _ b: Rect,
                                           tolerance: Double = Tolerance.placement) -> Bool {
        a.isClose(to: b, within: tolerance)
    }

    /// Whether one axis of an answer came back smaller than a request that was **not** the question —
    /// the recursion guard, per axis. The request being the question is what makes an answer a fact
    /// about the app rather than a fact about our own last concession to it.
    private static func shrankOffQuestion(_ actual: Double, requested: Double, question: Double) -> Bool {
        actual < requested - Tolerance.placement && !approximatelyEqualScalar(requested, question)
    }

    /// Two sizes within `Tolerance.placement` on both axes — the comparison a `SizeCorrection` is matched
    /// with.
    private static func approximatelyEqualSize(_ a: Size, _ b: Size,
                                               tolerance: Double = Tolerance.placement) -> Bool {
        a.isClose(to: b, within: tolerance)
    }

    /// Two scroll offsets within `Tolerance.placement` are "the same" — the guard that keeps a reveal of
    /// an already-in-view column a snap-place rather than a zero-distance transition.
    private static func approximatelyEqualScalar(_ a: Double, _ b: Double,
                                                 tolerance: Double = Tolerance.placement) -> Bool {
        abs(a - b) <= tolerance
    }
}
