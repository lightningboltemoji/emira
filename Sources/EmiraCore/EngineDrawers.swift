import Foundation

// A drawer holds one window off every workspace and brings it over the strip on demand. Opening and
// closing are transitions on one display like any other: the cover films the window, the real window is
// put in place behind it once its app is in front (the pin fence, pointed at the drawer), and its
// picture travels between the drawer and the display edge nearest it. Nothing on the strip moves.

extension Engine {

    // The commands

    static func handleToggleDrawer(_ s: inout State, _ name: String) -> [Effect] {
        guard let monitor = s.monitors.focused else { return [] }
        if let open = s.openDrawer, open.name == name, open.monitor == monitor {
            return closeDrawer(&s, focus: .back)
        }
        return openDrawer(&s, name, on: monitor, announcing: true)
    }

    static func handleOpenDrawer(_ s: inout State, _ name: String) -> [Effect] {
        guard let monitor = s.monitors.focused else { return [] }
        return openDrawer(&s, name, on: monitor, announcing: true)
    }

    static func handleCloseDrawer(_ s: inout State) -> [Effect] {
        guard let open = s.openDrawer, open.monitor == s.monitors.focused else { return [] }
        return closeDrawer(&s, focus: .back)
    }

    /// The occupant is evicted onto the strip, as `float off` brings a window in, and the window leaves
    /// wherever it was for the drawer, closed.
    static func handleMoveIntoDrawer(_ s: inout State, _ name: String) -> [Effect] {
        guard let monitor = s.monitors.focused, let window = s.world.focusedWindow,
              s.world.windows[window] != nil, s.world.drawers[name] != window else { return [] }
        var effects: [Effect] = []

        if let evicted = s.world.drawers[name] {
            if s.openDrawer?.name == name { s.openDrawer = nil }
            let before = strandedGeometry(&s)
            let beside = tiledAnchor(s)
            s.world.clearDrawer(of: evicted)
            s.world.setFloating(evicted, false)
            if s.world.participatesInTiling(evicted), !before.isEmpty {
                effects += arriveOnLayout(&s, evicted, beside: beside, old: before, announcingFocus: false,
                                          leavingDrawer: true)
            }
        }

        // Read before it leaves: where the cover draws it now is where its picture starts.
        let before = presentedFrame(s, window, on: monitor)
        if s.openDrawerWindow == window { s.openDrawer = nil }
        effects += departFromLayout(&s, window) { s in
            s.world.setFocus(nil)
            s.world.setDrawer(name, window)
        }
        effects += slideDrawer(&s, window, on: monitor, from: before, fencing: false)
        return effects + reassertTruthPlane(&s)
    }

    static func handleMoveOutOfDrawer(_ s: inout State) -> [Effect] {
        guard let window = s.world.focusedWindow, s.world.drawer(holding: window) != nil else { return [] }
        return tileDrawerWindow(&s, window)
    }

    static func handleToggleInDrawer(_ s: inout State, _ name: String) -> [Effect] {
        guard let window = s.world.focusedWindow, s.world.drawers[name] == window else {
            return handleMoveIntoDrawer(&s, name)
        }
        return tileDrawerWindow(&s, window)
    }

    // Opening and closing

    /// Over the strip on `monitor`, focusing the drawer's window. An open drawer is closed first, and
    /// the same drawer open on another display moves. `announcing` is false where the shell already
    /// moved focus.
    static func openDrawer(_ s: inout State, _ name: String, on monitor: MonitorId,
                           announcing: Bool) -> [Effect] {
        guard let window = s.world.drawers[name], let record = s.world.windows[window] else { return [] }
        // On its own Space, in the Dock or behind ⌘H: asking for it is the way back, and coming back
        // with focus reopens the drawer. A report can name it before its return is heard (an app
        // unhiding activates first), so the focus is kept for the return to find.
        guard !record.isMinimized, !s.world.isAppHidden(of: window),
              !s.world.fullScreen.contains(window) else {
            guard announcing else {
                s.world.setFocus(window)
                return []
            }
            return [.focus(window)]
        }
        guard s.drawerFrame(name, on: monitor) != nil else { return [] }

        // What an open drawer took focus from carries over to the next. Otherwise it's focus, unless
        // that's a drawer's own window, which a report can name before it opens, or the `nil` an app
        // passes through focusing a window emira has yet to meet: then where the user was working.
        let current = s.world.focusedWindow.flatMap { s.world.drawer(holding: $0) == nil ? $0 : nil }
        let returnFocus = s.openDrawer.map(\.returnFocus) ?? current ?? s.world.lastTiledFocus

        var effects: [Effect] = []
        var leaving: MonitorId?
        if let open = s.openDrawer {
            if open.name == name {
                // Open here already holds focus: losing it would have closed it.
                guard open.monitor != monitor else { return [] }
                leaving = open.monitor
            } else {
                effects += closeDrawer(&s, focus: .stays)
            }
        }

        // Read before the drawer moves: where each cover draws the window now.
        let before = presentedFrame(s, window, on: monitor)
        s.openDrawer = OpenDrawer(name: name, monitor: monitor, returnFocus: returnFocus)
        s.monitors.focus(monitor)
        s.world.setFocus(window)

        effects += slideDrawer(&s, window, on: monitor, from: before, fencing: true)
        // A move between displays is one journey in global space: the displacement seeded above is the
        // whole of it, and the display it leaves draws the same picture heading off its edge.
        if let leaving { effects += slideDrawer(&s, window, on: leaving, from: nil, fencing: false) }
        effects += reassertTruthPlane(&s)
        if announcing { effects.append(.focus(window)) }
        return effects
    }

    /// Where focus goes as a drawer closes.
    enum DrawerHandoff {
        /// Where it went already, which is what closed the drawer.
        case stays
        /// Back to what the drawer took it from.
        case back
        /// To the strip under it.
        case strip
    }

    /// Focus handed on is held until the window is parked.
    static func closeDrawer(_ s: inout State, focus handoff: DrawerHandoff) -> [Effect] {
        guard let open = s.openDrawer else { return [] }
        let window = s.world.drawers[open.name]
        let attached = s.world.monitor(open.monitor) != nil
        let before = window.flatMap { attached ? presentedFrame(s, $0, on: open.monitor) : nil }
        s.openDrawer = nil

        var effects: [Effect] = []
        // Only a window still standing in its drawer slides: one closing, minimizing or going full
        // screen is macOS's to animate, and one that left the drawer stays where it is.
        if let window, let before, isStanding(s, window) {
            effects += slideDrawer(&s, window, on: open.monitor, from: before, fencing: false)
            if handoff != .stays { s.motion.holdFocus(until: window, on: open.monitor) }
        }
        if handoff != .stays {
            let heir = handoff == .back ? drawerHeir(s, open) : stripHeir(s, on: open.monitor)
            s.world.setFocus(heir)
            if let heir { effects.append(.focus(heir)) }
        }
        return effects + reassertTruthPlane(&s)
    }

    /// What the drawer took focus from, if it's still in view, or else the strip under it.
    static func drawerHeir(_ s: State, _ open: OpenDrawer) -> WindowId? {
        if let back = open.returnFocus, s.world.windows[back] != nil, s.world.isOnScreen(back),
           s.world.drawer(holding: back) == nil {
            return back
        }
        return stripHeir(s, on: open.monitor)
    }

    /// The strip's own focus on `monitor`: where the user last worked on it, or its first window.
    static func stripHeir(_ s: State, on monitor: MonitorId) -> WindowId? {
        guard let shown = s.monitors.shown(on: monitor) else { return nil }
        let strip = s.workspaces[shown]
        return [s.world.lastTiledFocus, s.workspaces[lastFocusOf: shown]].compactMap { $0 }
            .first { strip.columnIndex(ofWindow: $0) != nil } ?? strip.allWindowIds.first
    }

    static func isStanding(_ s: State, _ id: WindowId) -> Bool {
        guard let window = s.world.windows[id], s.world.drawer(holding: id) != nil else { return false }
        return !window.isMinimized && !s.world.isAppHidden(of: id) && !s.world.fullScreen.contains(id)
    }

    /// Where `monitor`'s cover draws the window now, at rest: what it's drawing if it has it in scope,
    /// or else where the window stands, which for a parked drawer is off the display's edge.
    static func presentedFrame(_ s: State, _ id: WindowId, on monitor: MonitorId) -> Rect? {
        let drawn = s.motion.transition(of: monitor)?.windows.contains(id) == true
        if let name = s.world.drawer(holding: id) {
            if drawn { return s.drawerPresentation(of: id, on: monitor) }
            let parked = s.world.parkedSlots[id] != nil || !s.world.isOnScreen(id)
            return parked ? s.stowedFrame(name, on: monitor) : s.world.windows[id]?.frame
        }
        if drawn, let pin = s.metrics(of: monitor)?.pinFrames.first(where: { $0.window == id }) {
            return pin.frame
        }
        if drawn, let frame = naturalFrame(s, of: id, on: monitor, widths: s.motion.currentColumnWidths) {
            return frame
        }
        return s.world.windows[id]?.frame
    }

    /// Opens or extends `monitor`'s cover with the window in scope, its picture travelling from `before`
    /// to wherever the drawer now has it. `fencing` holds the teleport until its app is in front, as a
    /// pin's fence does.
    static func slideDrawer(_ s: inout State, _ id: WindowId, on monitor: MonitorId, from before: Rect?,
                            fencing: Bool) -> [Effect] {
        guard s.config.coverMode.covers,
              let after = s.drawerPresentation(of: id, on: monitor) else { return [] }
        if animates(s, .drawer), let before, !approximatelyEqual(before, after) {
            s.motion.displaceWindow(id, by: before.delta(from: after), params: s.config.spring,
                                    on: monitor)
        }
        // A pin it passes over is drawn under it rather than cut through it.
        let pins = (s.metrics(of: monitor)?.pinFrames ?? []).filter { pin in
            pin.frame.intersects(after) || before.map(pin.frame.intersects) == true
        }.map(\.window)
        // A window veiled before or after stands in, carrying its veil: the base is filmed without
        // emira's own windows, so left there it would show unveiled for the length of the cover.
        var standing = Set((s.scrims[monitor] ?? []).map(\.window))
            .union((s.scrimBindings()[monitor] ?? []).map(\.window))
        // So is a window focus left it for, which macOS has already put in front of it.
        if let over = drawnOver(s, id, on: monitor) { standing.insert(over) }
        standing = standing.filter { $0 != id && !pins.contains($0) && !s.belongsToOpenDrawer($0) }
        let scope = s.stackingOrder(of: Array(standing)) + pins + [id]
        var effects: [Effect]
        if s.motion.isTransitioning(on: monitor) {
            effects = captures(s, s.motion.extendTransition(scope: scope, on: monitor), on: monitor)
        } else {
            s.motion.openTransition(scope: scope, on: monitor)
            effects = captures(s, scope, on: monitor)
        }
        if fencing {
            // In the same head batch as the capture, so the activation overlaps it.
            s.motion.requirePin(id, over: [], holdingFocus: false, on: monitor)
            effects += askNextPin(&s, on: monitor)
        }
        return effects
    }

    /// The window the glass shows over a closing drawer: one focus has gone to that stands across it,
    /// unless that focus is held until the drawer's window is parked. Only a window the cover can place:
    /// a strip window on this display, or a pin. One merely beside it, as a window going into a drawer
    /// leaves its successor, stays under it, so the window can be seen going.
    static func drawnOver(_ s: State, _ id: WindowId, on monitor: MonitorId) -> WindowId? {
        guard s.openDrawerWindow != id, let focused = s.world.focusedWindow, focused != id,
              !s.motion.isGatingFocus(on: monitor),
              let frame = s.world.windows[focused]?.frame,
              s.world.windows[id]?.frame.intersects(frame) == true else { return nil }
        if s.world.pins[focused]?.monitor == monitor { return focused }
        guard let home = s.workspaces.workspace(of: focused), s.monitors.shown(on: monitor) == home,
              s.world.isOnScreen(focused) else { return nil }
        return focused
    }

    // Losing focus closes a drawer

    /// Whatever moved focus, it either stayed in the drawer or the drawer closes, leaving focus where it
    /// went. A drawer whose display left closes with nothing to slide.
    static func settleDrawer(on event: Event, into s: inout State, effects: inout [Effect]) {
        if case .tick = event { return }
        guard let open = s.openDrawer else { return }
        guard s.world.monitor(open.monitor) != nil else {
            s.openDrawer = nil
            effects += reassertTruthPlane(&s)
            return
        }
        if s.openDrawerWindow != nil, s.belongsToOpenDrawer(s.world.focusedWindow) { return }
        effects += closeDrawer(&s, focus: .stays)
    }

    /// Focusing a window raises it within its app, over the dialogs that opened out of it, so they're
    /// raised again after it on the same lane.
    static func raiseDrawerFloats(_ s: State, effects: inout [Effect]) {
        guard let open = s.openDrawer, let window = s.openDrawerWindow,
              let last = effects.lastIndex(where: { effect in
                  switch effect {
                  case .focus(let id), .confirmFocus(let id, _, _): return id == window
                  default: return false
                  }
              }) else { return }
        let floats = s.world.windows.values.filter { other in
            other.id != window && s.world.opened(other.id, outOf: window) && s.world.isOnScreen(other.id)
                && s.world.monitor(drawing: other.frame) == open.monitor
        }.map(\.id)
        guard !floats.isEmpty else { return }
        effects.insert(contentsOf: s.stackingOrder(of: floats).map(Effect.raise), at: last + 1)
    }

    // Reports

    /// `nil` for a window no drawer has a say in. Focus on a closed drawer's window (Cmd-Tab, a Dock
    /// click, the app raising itself) opens it on the acting display: the drawer's version of never
    /// being focused on something you can't see.
    static func focusIntoDrawer(_ s: inout State, _ id: WindowId) -> [Effect]? {
        if s.belongsToOpenDrawer(id) {
            s.world.setFocus(id)
            return []
        }
        guard let name = s.world.drawer(holding: id), let monitor = s.monitors.focused else { return nil }
        return openDrawer(&s, name, on: monitor, announcing: false)
    }

    /// A window opened now is followed into its drawer, as one a rule sends to a workspace is followed
    /// there; one met at launch is put away silently.
    static func arriveInDrawer(_ s: inout State, _ snapshot: WindowSnapshot, _ name: String) -> [Effect] {
        guard !snapshot.wasAlreadyOpen, let monitor = s.monitors.focused else { return reassertTruthPlane(&s) }
        return openDrawer(&s, name, on: monitor, announcing: true)
    }

    /// Closing, minimizing or hiding the window: an open drawer closes and hands focus back, with nothing
    /// to slide, since macOS is animating the window away.
    static func departFromDrawer(_ s: inout State, _ id: WindowId,
                                 _ leave: (inout State) -> Void) -> [Effect] {
        let wasOpen = s.openDrawerWindow == id
        leave(&s)
        guard wasOpen else { return reassertTruthPlane(&s) }
        return closeDrawer(&s, focus: .back)
    }

    /// Back with focus, it opens where the user is; back without, it's put away.
    static func returnToDrawer(_ s: inout State, _ id: WindowId, focusing: Bool,
                               _ back: (inout State) -> Void) -> [Effect] {
        back(&s)
        guard focusing || s.world.focusedWindow == id, let name = s.world.drawer(holding: id),
              let monitor = s.monitors.focused else { return reassertTruthPlane(&s) }
        return openDrawer(&s, name, on: monitor, announcing: focusing)
    }

    /// A drag that only moved the open drawer's window is put back; one that dropped it on another
    /// display moves the drawer there.
    static func dropDrawerAcrossDisplays(_ s: inout State) -> [Effect]? {
        guard let id = s.drag.subject, let open = s.openDrawer, s.world.drawers[open.name] == id,
              let dropped = s.world.windows[id]?.frame,
              let to = s.world.monitor(drawing: dropped), to != open.monitor else { return nil }
        s.drag = .idle
        return openDrawer(&s, open.name, on: to, announcing: false)
    }

    // The window's other verbs

    /// Out of the drawer onto `destination`, as a rule would have put it there. Without `follow`, focus
    /// goes back where an open drawer took it from.
    static func moveDrawerWindow(_ s: inout State, _ id: WindowId, to destination: WorkspaceName,
                                 follow: Bool) -> [Effect] {
        guard let monitor = s.monitors.focused else { return [] }
        let open = s.openDrawer.flatMap { s.world.drawers[$0.name] == id ? $0 : nil }
        guard destination != s.monitors.shown else { return tileDrawerWindow(&s, id) }

        let frame = presentedFrame(s, id, on: monitor) ?? s.world.windows[id]?.frame
        let old = snapshots(s, of: [monitor, s.monitors.monitor(of: destination)]).map { snapshot in
            frame.map { snapshot.monitor == monitor ? snapshot.including(id, at: $0) : snapshot }
                ?? snapshot
        }
        if open != nil { s.openDrawer = nil }
        s.world.setFloating(id, false)
        s.reconcileTiling()
        let edit = s.move(window: id, to: destination,
                          insertingAfter: s.workspaces[lastFocusOf: destination])
        if let dead = edit.destroyedColumn { s.motion.removeColumnWidthAnimator(dead) }
        s.workspaces[lastFocusOf: destination] = id
        s.applySoloFullscreen(on: s.monitors.shown, destination)

        if follow {
            return switchWorkspace(&s, to: destination, focusing: id, mover: id, animatingFrom: old,
                                   travelling: id, leavingDrawer: id)
        }
        let heir = open.map { drawerHeir(s, $0) } ?? tiledAnchor(s)
        s.world.setFocus(heir)
        let effects = finishStructuralEdit(&s, LayoutEdit(moved: true, destroyedColumn: nil),
                                           focused: heir, mover: id, animatingFrom: old, travelling: id,
                                           leavingDrawer: id)
        return heir.map { effects + [.focus($0)] } ?? effects
    }

    /// Out of the drawer onto the strip in view, from where it stands, keeping focus.
    static func tileDrawerWindow(_ s: inout State, _ id: WindowId) -> [Effect] {
        let before = strandedGeometry(&s)
        let beside = tiledAnchor(s)
        if s.openDrawerWindow == id { s.openDrawer = nil }
        s.world.setFloating(id, false)
        guard s.world.participatesInTiling(id), !before.isEmpty else { return reassertTruthPlane(&s) }
        return arriveOnLayout(&s, id, beside: beside, old: before, announcingFocus: false,
                              leavingDrawer: true)
    }

    /// The open drawer to another display, staying a drawer.
    static func moveDrawerToMonitor(_ s: inout State, _ ref: MonitorRef) -> [Effect] {
        guard let open = s.openDrawer, let target = s.resolve(ref), target != open.monitor else { return [] }
        return openDrawer(&s, open.name, on: target, announcing: false)
    }

    /// As `debug move` puts a window on a workspace: no cover, and the drawer left closed.
    static func debugMoveToDrawer(_ s: inout State, _ selector: WindowSelector, _ name: String) -> [Effect] {
        let candidates = s.world.windows.keys.sorted().filter { id in
            switch selector {
            case .id(let wanted): return id == wanted
            case .app(let bundle): return s.world.windows[id]?.bundleId == bundle
            }
        }
        guard let window = candidates.first, s.world.drawers[name] != window else { return [] }
        if s.openDrawer?.name == name || s.openDrawerWindow == window { s.openDrawer = nil }
        let leaving = s.world.focusedWindow == window
        let index = s.layout.columnIndex(ofWindow: window)
        if let evicted = s.world.setDrawer(name, window) { s.world.setFloating(evicted, false) }
        s.reconcileTiling()
        guard leaving else { return reassertTruthPlane(&s) }
        let heir = successor(s.layout, column: nil, at: index, recent: nil, anchor: tiledAnchor(s))
        s.world.setFocus(heir)
        return reassertTruthPlane(&s) + (heir.map { [.focus($0)] } ?? [])
    }

    /// The empty drawer is the one refusal a script needs, so it can fall back to launching the app.
    public static func refusal(of command: Command, in s: State) -> String? {
        switch command {
        case .toggleDrawer(let name), .openDrawer(let name):
            return s.world.drawers[name] == nil ? "drawer \"\(name)\" is empty" : nil
        default:
            return nil
        }
    }
}
