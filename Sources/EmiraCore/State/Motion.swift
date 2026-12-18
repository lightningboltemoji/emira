import Foundation
import EmiraMotion

/// Arrays of these run bottom to top.
public struct LayerBinding: Sendable, Equatable, Codable {
    public let window: WindowId
    public let layer: LayerId
    public let isFocused: Bool

    public init(window: WindowId, layer: LayerId, isFocused: Bool = false) {
        self.window = window
        self.layer = layer
        self.isFocused = isFocused
    }
}

/// `TransitionSession.Phase` plus `idle`, the case a session can't represent: its own absence.
public enum MotionPhase: Sendable, Equatable {
    case idle
    case capturing
    case raising
    case covered
}

public struct TransitionSession: Sendable, Equatable, Codable {
    public enum Phase: Sendable, Equatable, Codable {
        case capturing
        case raising
        case covered
    }

    public private(set) var phase: Phase
    /// Bottom to top as the desktop stacks it, supplied by the caller. Grows, never shrinks: removing
    /// one would abandon a layer and a teleport mid-flight.
    public private(set) var windows: [WindowId]
    public private(set) var pendingCaptures: Set<WindowId>
    public private(set) var awaitingLanding: Set<WindowId>
    public private(set) var layerIds: [WindowId: LayerId]
    /// Drawn on top for the whole transition, so a swap reads as a swap. Re-applied after every
    /// `extendCover`, since additions land on top.
    public private(set) var elevated: WindowId?
    /// Windows handed in from another display's strips, which this display's layout can't place:
    /// unnamed, a departing window's layer would freeze where it was filmed.
    public private(set) var carried: Set<WindowId> = []
    /// Asked one at a time: two focus requests in flight supersede each other in the shell, and the
    /// second would drop the first's activation.
    private(set) var pendingPins: [WindowId] = []
    private(set) var askingPin: WindowId?
    /// Never drained: a window that has landed over a band is exactly one the pin must stay above.
    private(set) var atRisk: [WindowId: Set<WindowId>] = [:]
    /// While any of these is in flight the owed focus stays owed: focusing anything else puts its app
    /// back above the pin.
    private(set) var clearance: Set<WindowId> = []

    /// The focus the stills were filmed under, held so a window a retarget adds agrees with the rest.
    public private(set) var focusedWindow: WindowId?

    public internal(set) var pinch: Pinch?
    /// A workspace switch's alone.
    public internal(set) var dissolve: Dissolve?

    init(windows: [WindowId], elevated: WindowId? = nil) {
        self.phase = .capturing
        self.windows = windows
        self.pendingCaptures = Set(windows)
        self.awaitingLanding = Set(windows)
        self.layerIds = [:]
        self.elevated = elevated
    }

    mutating func markCaptured(_ id: WindowId) { pendingCaptures.remove(id) }

    mutating func elevate(_ id: WindowId) { elevated = id }

    mutating func carry(_ id: WindowId) { carried.insert(id) }

    /// Additions land on top, not in strip order.
    mutating func extend(with newcomers: [WindowId]) -> [WindowId] {
        let known = Set(windows)
        let added = newcomers.filter { !known.contains($0) }
        guard !added.isEmpty else { return [] }
        windows.append(contentsOf: added)
        pendingCaptures.formUnion(added)
        return added
    }

    /// Excluding pending captures matters: the shell binds each layer id once and skips a window with
    /// no still, so naming one still being filmed spends its only chance at a layer.
    var unboundWindows: [WindowId] {
        windows.filter { layerIds[$0] == nil && !pendingCaptures.contains($0) }
    }

    mutating func bindLayers(_ ids: [WindowId: LayerId]) {
        guard hasLayers else { return }
        layerIds.merge(ids) { _, new in new }
    }

    mutating func markLanded(_ id: WindowId) {
        awaitingLanding.remove(id)
        clearance.remove(id)
    }

    /// A pin already asked about is asked again if `over` grew: its answer covers only what it was
    /// asked about. `holdingFocus` keeps the owed focus owed until `windows` land, which only windows
    /// on their way into the band will.
    mutating func requirePin(_ pin: WindowId, over windows: [WindowId], holdingFocus: Bool = true) {
        if holdingFocus { clearance.formUnion(windows) }
        let known = atRisk[pin, default: []]
        atRisk[pin] = known.union(windows)
        guard !pendingPins.contains(pin) else { return }
        if askingPin == pin, known.isSuperset(of: windows) { return }
        pendingPins.append(pin)
    }

    /// Focus owed on this display waits for `window` to land: a drawer handing focus back mustn't bring
    /// the strip forward over its window before it's parked.
    mutating func holdFocus(until window: WindowId) {
        clearance.insert(window)
    }

    mutating func nextPinToConfirm() -> (pin: WindowId, over: Set<WindowId>)? {
        guard askingPin == nil, !pendingPins.isEmpty else { return nil }
        let pin = pendingPins.removeFirst()
        askingPin = pin
        return (pin, atRisk[pin, default: []])
    }

    mutating func confirmPin(_ id: WindowId) {
        guard askingPin == id else { return }
        askingPin = nil
    }

    var isPinCleared: Bool { askingPin == nil && pendingPins.isEmpty }

    /// Grows, never shrinks, or a re-teleport that moves nothing would dissolve the cover onto reals
    /// still in flight. `holdTimeout` bounds the wait.
    mutating func armLandings<S: Sequence>(_ moved: S) where S.Element == WindowId {
        awaitingLanding.formUnion(moved)
    }

    /// For the first teleport, when nothing is in flight yet.
    mutating func setLandings<S: Sequence>(_ moved: S) where S.Element == WindowId {
        awaitingLanding = Set(moved)
    }

    mutating func raiseCover(layerIds: [WindowId: LayerId], focused: WindowId?) {
        guard phase == .capturing else { return }
        self.layerIds = layerIds
        self.focusedWindow = focused
        self.phase = .raising
    }

    mutating func confirmCover() {
        guard phase == .raising else { return }
        phase = .covered
    }

    public var captureComplete: Bool { pendingCaptures.isEmpty }
    public var landingComplete: Bool { awaitingLanding.isEmpty }
    /// Spelled as the phases with a layer tree, so a phase added later has to choose a side.
    public var hasLayers: Bool { phase == .raising || phase == .covered }

    public var bindings: [LayerBinding] {
        windows.compactMap { w in binding(for: w) }
    }

    /// The one place a `LayerBinding` is made, so newcomers and the raise agree on focus.
    func binding(for window: WindowId) -> LayerBinding? {
        layerIds[window].map {
            LayerBinding(window: window, layer: $0, isFocused: window == focusedWindow)
        }
    }

    public func layerId(for id: WindowId) -> LayerId? { layerIds[id] }

    public var elevatedLayer: LayerId? { elevated.flatMap { layerIds[$0] } }

    mutating func advancePinch(by dt: Double) {
        pinch?.advance(by: dt)
        dissolve?.advance(by: dt)
    }

    var isPinchSettled: Bool { (pinch?.isSettled ?? true) && (dissolve?.isSettled ?? true) }
}

public struct Viewport: Sendable, Equatable, Codable {
    public internal(set) var offset: Animator
    public internal(set) var transition: TransitionSession?
    /// Counts re-aims, not frames, so the shell's hold deadline re-arms on every redirect, including
    /// the ones that leave `offset.target` where it was.
    public internal(set) var retargetGeneration: UInt64
    /// Whether anything has been put in motion here since the last cover came down, which prices that
    /// cover's dissolve. On the viewport rather than the session: an edit seeds its displacements
    /// before the session it rides is opened.
    public internal(set) var animated: Bool

    init(offset: Animator) {
        self.offset = offset
        self.transition = nil
        self.retargetGeneration = 0
        self.animated = false
    }
}

/// A parameter, since displacements and widths are keyed by ids that outlive a workspace and a
/// display; `State.contents(of:)` says which are this display's.
public struct MonitorContents: Sendable, Equatable {
    public let windows: Set<WindowId>
    public let columns: Set<ColumnId>

    public init(windows: Set<WindowId> = [], columns: Set<ColumnId> = []) {
        self.windows = windows
        self.columns = columns
    }

    public func union(_ other: MonitorContents) -> MonitorContents {
        MonitorContents(windows: windows.union(other.windows), columns: columns.union(other.columns))
    }
}

public struct Motion: Sendable, Equatable, Codable {
    private var viewports: [MonitorId: Viewport]
    /// Used only while no display is attached, as `Monitors.unattached` is.
    private var detached: Viewport
    /// Stored so a display arriving later opens at the configured feel.
    private var spring: SpringParams
    public private(set) var windowAnimators: [WindowId: RectAnimator]
    /// Animating the width rather than each window's rect keeps every column to its right in lockstep.
    public private(set) var columnWidths: [ColumnId: Animator]
    public private(set) var focusRing: RectAnimator?
    /// One for every display, so `Effect.setLayerFrame` needs no monitor to route by.
    private var nextLayerRaw: UInt64

    public init(viewportOffset: Double = 0, params: SpringParams = .smooth) {
        self.viewports = [:]
        self.detached = Viewport(offset: Animator(value: viewportOffset, params: params))
        self.spring = params
        self.windowAnimators = [:]
        self.columnWidths = [:]
        self.focusRing = nil
        self.nextLayerRaw = 1
    }

    // Which display's viewport
    //
    // `nil` names the detached slot, so a switch works before the first `screensChanged`.

    public func viewport(of id: MonitorId?) -> Viewport {
        guard let id else { return detached }
        return viewports[id] ?? Viewport(offset: Animator(value: 0, params: spring))
    }

    public func offset(of id: MonitorId?) -> Animator { viewport(of: id).offset }

    public func transition(of id: MonitorId?) -> TransitionSession? { viewport(of: id).transition }

    /// Sorted, so the effect stream is the same on every run.
    public var transitioningMonitors: [MonitorId] {
        viewports.filter { $0.value.transition != nil }.keys.sorted()
    }

    public var coveredMonitors: [MonitorId] {
        transitioningMonitors.filter { isCovered(on: $0) }
    }

    private mutating func withViewport(_ id: MonitorId?, _ body: (inout Viewport) -> Void) {
        guard let id else { return body(&detached) }
        var viewport = viewports[id] ?? Viewport(offset: Animator(value: 0, params: spring))
        body(&viewport)
        viewports[id] = viewport
    }

    /// A display's structure outlives it, its motion doesn't. The detached slot moves onto the first
    /// display to arrive and off the last to leave, so a lid close and reopening are one scroll.
    /// Returns the displays whose session went with them: each still has an overlay to take down.
    @discardableResult
    public mutating func reconcile(_ ids: [MonitorId]) -> [MonitorId] {
        guard !ids.isEmpty else {
            if let survivor = viewports.keys.sorted().first { detached = viewports[survivor]! }
            let abandoned = transitioningMonitors
            detached.transition = nil
            viewports.removeAll()
            return abandoned
        }
        let wasDetached = viewports.isEmpty
        let abandoned = transitioningMonitors.filter { !ids.contains($0) }
        viewports = viewports.filter { ids.contains($0.key) }
        if wasDetached {
            viewports[ids[0]] = detached
            detached.transition = nil
        }
        return abandoned
    }

    // The clock (Event.tick)

    /// Scoped to `monitors`: a structural edit's displacement is what its cover raises onto, and
    /// another display's ticks would decay it during this one's capture.
    public mutating func advance(by dt: Double, on monitors: [MonitorId],
                                 holding contents: MonitorContents) {
        for id in monitors {
            withViewport(id) {
                $0.offset.advance(by: dt)
                $0.transition?.advancePinch(by: dt)
            }
        }
        for id in contents.windows { windowAnimators[id]?.advance(by: dt) }
        for id in contents.columns { columnWidths[id]?.advance(by: dt) }
    }

    // Points, as everything here is: 30 pt/s is half a point per 60 Hz frame.
    static let settleEpsilon = 0.5
    static let settleVelocityEpsilon = 30.0

    private static func arrived(_ animator: Animator) -> Bool {
        animator.isSettled(epsilon: settleEpsilon, velocityEpsilon: settleVelocityEpsilon)
    }

    private static func arrived(_ animator: RectAnimator) -> Bool {
        animator.isSettled(epsilon: settleEpsilon, velocityEpsilon: settleVelocityEpsilon)
    }

    public func isSettled(on id: MonitorId, holding contents: MonitorContents) -> Bool {
        Self.arrived(offset(of: id))
            && (transition(of: id)?.isPinchSettled ?? true)
            && contents.windows.allSatisfy { windowAnimators[$0].map(Self.arrived) ?? true }
            && contents.columns.allSatisfy { columnWidths[$0].map(Self.arrived) ?? true }
    }

    /// The frame clock's question, asked across every display since there's one clock.
    public var isSettled: Bool {
        viewports.values.allSatisfy {
            Self.arrived($0.offset) && ($0.transition?.isPinchSettled ?? true)
        }
            && windowAnimators.values.allSatisfy(Self.arrived)
            && columnWidths.values.allSatisfy(Self.arrived)
    }

    /// Not `isSettled`: the focus ring runs the clock but never holds a cover up.
    public var needsFrames: Bool { isTransitioning || !isFocusRingSettled }

    public mutating func retargetViewport(to offset: Double, on id: MonitorId?) {
        let spring = self.spring
        withViewport(id) {
            $0.retargetGeneration &+= 1
            $0.offset.params = spring          // see `glideViewport`: the last aim names the spring
            $0.offset.retarget(to: offset)
            // An aim at where the strip already rests moves nothing.
            if !Self.arrived($0.offset) { $0.animated = true }
        }
    }

    public mutating func snapViewport(to offset: Double, on id: MonitorId?) {
        let spring = self.spring
        withViewport(id) {
            $0.retargetGeneration &+= 1
            $0.offset.params = spring
            $0.offset.snap(to: offset)
        }
    }

    /// Doesn't bump `retargetGeneration`: a drag re-aims nothing, and bumping it would re-arm the hold
    /// deadline every frame. Writes `current` and `target` together, so a dragged offset has always
    /// arrived and `advance` needs no special case.
    public mutating func driveViewport(to offset: Double, on id: MonitorId?) {
        withViewport(id) { $0.offset.snap(to: offset) }
    }

    /// `params` per call: `free` coasts under the spring its projection was measured with, and
    /// `magnet` arrives like any other column. The last aim names the spring, so a glide can't
    /// outlive its gesture.
    public mutating func glideViewport(to offset: Double, velocity: Double,
                                       under params: SpringParams, on id: MonitorId?) {
        withViewport(id) {
            $0.retargetGeneration &+= 1        // the lift *is* a re-aim: the destination is changing
            $0.offset.params = params
            $0.offset.retarget(to: offset)
            $0.offset.launch(velocity)
            if !Self.arrived($0.offset) { $0.animated = true }
        }
    }

    public func retargetGeneration(of id: MonitorId?) -> UInt64 { viewport(of: id).retargetGeneration }

    public mutating func setSpring(_ params: SpringParams) {
        spring = params
        detached.offset.params = params
        for id in viewports.keys { viewports[id]?.offset.params = params }
    }

    // Per-window displacements (the structural edit, in flight)

    /// Accumulates: a repeated keybind lands mid-flight, and rebuilding would send the layer back to
    /// the start.
    public mutating func displaceWindow(_ id: WindowId, by delta: Rect,
                                        params: SpringParams = .smooth, on monitor: MonitorId?) {
        withViewport(monitor) {
            $0.retargetGeneration &+= 1
            $0.animated = true
        }
        if windowAnimators[id] != nil {
            windowAnimators[id]?.nudge(by: delta)
        } else {
            windowAnimators[id] = RectAnimator(displacement: delta, params: params)
        }
    }

    public func displacement(of id: WindowId) -> Rect { windowAnimators[id]?.current ?? .zero }

    public mutating func removeWindowAnimator(_ id: WindowId) { windowAnimators[id] = nil }

    public func windowAnimator(_ id: WindowId) -> RectAnimator? { windowAnimators[id] }

    // Column widths (the strip's own geometry, in flight)

    /// A column already in motion is re-aimed, or a repeated press would send it back to where the
    /// last one started.
    public mutating func animateColumnWidth(_ id: ColumnId, from: Double, to: Double,
                                            params: SpringParams = .smooth, on monitor: MonitorId?) {
        withViewport(monitor) {
            $0.retargetGeneration &+= 1
            $0.animated = true
        }
        if columnWidths[id] != nil {
            columnWidths[id]?.retarget(to: to)
        } else {
            var animator = Animator(value: from, params: params)
            animator.retarget(to: to)
            columnWidths[id] = animator
        }
    }

    public var currentColumnWidths: [ColumnId: Double] {
        columnWidths.mapValues(\.current)
    }

    public func columnWidth(_ id: ColumnId) -> Animator? { columnWidths[id] }

    public mutating func removeColumnWidthAnimator(_ id: ColumnId) { columnWidths[id] = nil }

    // The focus ring
    //
    // Outside `isSettled`, never bumps `retargetGeneration`, and left alone by `closeTransition`: it
    // outlives the cover.

    public mutating func nudgeFocusRing(by delta: Rect, params: SpringParams) {
        if focusRing != nil {
            focusRing?.nudge(by: delta)
        } else {
            focusRing = RectAnimator(displacement: delta, params: params)
        }
    }

    /// Separate from `advance(by:)`: the ring travels during a capture head, and the strip mustn't.
    public mutating func advanceFocusRing(by dt: Double) { focusRing?.advance(by: dt) }

    public mutating func clearFocusRing() { focusRing = nil }

    public var focusRingDisplacement: Rect { focusRing?.current ?? .zero }

    var isFocusRingSettled: Bool {
        focusRing?.isSettled(epsilon: Self.settleEpsilon,
                             velocityEpsilon: Self.settleVelocityEpsilon) ?? true
    }

    // Transition sessions, one per display

    public func phase(of id: MonitorId?) -> MotionPhase {
        switch transition(of: id)?.phase {
        case .none:       return .idle
        case .capturing:  return .capturing
        case .raising:    return .raising
        case .covered:    return .covered
        }
    }

    public func isTransitioning(on id: MonitorId?) -> Bool { phase(of: id) != .idle }

    public var isTransitioning: Bool {
        detached.transition != nil || viewports.values.contains { $0.transition != nil }
    }

    public func isCovered(on id: MonitorId?) -> Bool { phase(of: id) == .covered }

    /// The presentation plane's question, where `isCovered` is the truth plane's: a newcomer swept in
    /// during the raise owes its layer either way.
    public func hasLayers(on id: MonitorId?) -> Bool { transition(of: id)?.hasLayers ?? false }

    public mutating func openTransition(scope windows: [WindowId], elevated: WindowId? = nil,
                                        on id: MonitorId?) {
        withViewport(id) {
            guard $0.transition == nil else { return }
            $0.transition = TransitionSession(windows: windows, elevated: elevated)
        }
    }

    public mutating func markCaptured(_ id: WindowId) {
        detached.transition?.markCaptured(id)
        for monitor in viewports.keys { viewports[monitor]?.transition?.markCaptured(id) }
    }

    public mutating func elevate(_ window: WindowId, on id: MonitorId?) {
        withViewport(id) { $0.transition?.elevate(window) }
    }

    public mutating func carry(_ window: WindowId, on id: MonitorId?) {
        withViewport(id) { $0.transition?.carry(window) }
    }

    public mutating func beginPinch(from leaving: WorkspaceName, to arriving: WorkspaceName,
                                    movers: Set<WindowId>, width: Double, settings: WorkspacePinch,
                                    on id: MonitorId?) {
        withViewport(id) {
            guard var session = $0.transition else { return }
            $0.retargetGeneration &+= 1
            $0.animated = true
            session.pinch = Pinch(switching: settings, width: width, interrupting: session.pinch)
            session.dissolve = Dissolve(from: leaving, to: arriving, movers: movers, settings: settings,
                                        interrupting: session.dissolve)
            $0.transition = session
        }
    }

    /// Leaves a switch's pinch alone: a scroll inside it is already pulled back, and a shallower pinch
    /// would cut the switch short.
    public mutating func beginScrollPinch(travel: Double, width: Double, settings: WindowPinch,
                                          under spring: SpringParams, on id: MonitorId?) {
        withViewport(id) {
            guard var session = $0.transition, session.dissolve == nil,
                  (settings.depth > 0 && travel > 0) || session.pinch != nil else { return }
            $0.animated = true
            session.pinch = Pinch(scrolling: travel, settings: settings, under: spring, width: width,
                                  interrupting: session.pinch)
            $0.transition = session
        }
    }

    /// For a switch that doesn't pinch landing on one that did: its workspaces are drawn where they
    /// stand, not where a dissolve would draw them. A pinch still running pops back on its own.
    public mutating func endDissolve(on id: MonitorId?) {
        withViewport(id) { $0.transition?.dissolve = nil }
    }

    public func elevatedLayer(on id: MonitorId?) -> LayerId? { transition(of: id)?.elevatedLayer }

    public mutating func extendTransition(scope newcomers: [WindowId], on id: MonitorId?) -> [WindowId] {
        var added: [WindowId] = []
        withViewport(id) {
            guard var t = $0.transition else { return }
            added = t.extend(with: newcomers)
            $0.transition = t
        }
        return added
    }

    public mutating func extendCover(on id: MonitorId?) -> [LayerBinding] {
        guard var t = transition(of: id), t.hasLayers else { return [] }
        let unbound = t.unboundWindows
        guard !unbound.isEmpty else { return [] }
        var ids: [WindowId: LayerId] = [:]
        for w in unbound { ids[w] = mintLayerId() }
        t.bindLayers(ids)
        withViewport(id) { $0.transition = t }
        return unbound.compactMap { t.binding(for: $0) }
    }

    /// Only before the cover is raised; one that's up comes down by a dissolve.
    /// `State.abortTransition` is the way in.
    mutating func abortTransition(on id: MonitorId?) {
        guard transition(of: id)?.phase == .capturing else { return }
        closeTransition(on: id)
    }

    public mutating func raiseCover(on id: MonitorId?, focused: WindowId?) {
        guard var t = transition(of: id), t.phase == .capturing else { return }
        var ids: [WindowId: LayerId] = [:]
        for w in t.windows { ids[w] = mintLayerId() }
        t.raiseCover(layerIds: ids, focused: focused)
        withViewport(id) { $0.transition = t }
    }

    /// A report for a cover already down, or replaced, is a no-op.
    public mutating func confirmCover(on id: MonitorId?) {
        withViewport(id) { $0.transition?.confirmCover() }
    }

    public mutating func markLanded(_ id: WindowId) {
        detached.transition?.markLanded(id)
        for monitor in viewports.keys { viewports[monitor]?.transition?.markLanded(id) }
    }

    public mutating func armLandings<S: Sequence>(_ moved: S, replacing: Bool = false,
                                                  on id: MonitorId?) where S.Element == WindowId {
        withViewport(id) {
            if replacing { $0.transition?.setLandings(moved) } else { $0.transition?.armLandings(moved) }
        }
    }

    /// Widths and displacements are dropped, not snapped, since `Layout` derives their resting values,
    /// and only with the last cover down, since they're the whole desktop's. `State.closeTransition`
    /// is the way in: the trackpad latch has to die with the session. Returns the seconds the cover
    /// takes to dissolve.
    @discardableResult
    mutating func closeTransition(on id: MonitorId?) -> Double {
        guard transition(of: id) != nil else { return Self.snappedFade }
        var animated = false
        withViewport(id) {
            animated = $0.animated
            $0.animated = false
            $0.offset.snap(to: $0.offset.target)
            $0.transition = nil
        }
        if !isTransitioning {
            windowAnimators.removeAll()
            columnWidths.removeAll()
        }
        return animated ? Self.animatedFade : Self.snappedFade
    }

    /// A cover only comes off a desktop that already matches it, so any length is safe. One that
    /// animated nothing raised onto the finished desktop, and a long fade there reads as lag.
    public static let animatedFade = 0.22
    public static let snappedFade = 0.04

    // Readiness queries (policy gates the reducer reads)

    public func isReadyToRaise(on id: MonitorId?) -> Bool {
        guard let t = transition(of: id) else { return false }
        return t.phase == .capturing && t.captureComplete
    }

    /// Not gated on the cover being on screen: a layer is owed from the moment the tree exists.
    public func isReadyToExtend(on id: MonitorId?) -> Bool {
        guard let t = transition(of: id) else { return false }
        return t.hasLayers && !t.unboundWindows.isEmpty
    }

    /// The teleport gate: the cover is on the glass, and every pin it leaves a band clear for is
    /// confirmed on top.
    public func mayPlace(on id: MonitorId?) -> Bool {
        switch phase(of: id) {
        case .idle:                  return true
        case .capturing, .raising:   return false
        case .covered:               return transition(of: id)?.isPinCleared ?? true
        }
    }

    public func isPinCleared(on id: MonitorId?) -> Bool {
        transition(of: id)?.isPinCleared ?? true
    }

    /// One predicate, since what holds a focus back and what pays it out must not drift apart.
    public func isGatingFocus(on id: MonitorId?) -> Bool {
        guard let t = transition(of: id) else { return false }
        return !t.isPinCleared || !t.clearance.isEmpty
    }

    /// Empty with no session, so the focus debt falls due at every exit.
    public func pinClearance(on id: MonitorId?) -> Set<WindowId> {
        transition(of: id)?.clearance ?? []
    }

    public mutating func requirePin(_ pin: WindowId, over windows: [WindowId], holdingFocus: Bool = true,
                                    on id: MonitorId?) {
        guard let id, viewports[id]?.transition != nil else { return }
        viewports[id]?.transition?.requirePin(pin, over: windows, holdingFocus: holdingFocus)
    }

    public mutating func holdFocus(until window: WindowId, on id: MonitorId?) {
        guard let id, viewports[id]?.transition != nil else { return }
        viewports[id]?.transition?.holdFocus(until: window)
    }

    public mutating func nextPinToConfirm(on id: MonitorId?) -> (pin: WindowId, over: Set<WindowId>)? {
        guard let id else { return nil }
        return viewports[id]?.transition?.nextPinToConfirm()
    }

    public mutating func confirmPin(_ pin: WindowId, on id: MonitorId?) {
        guard let id else { return }
        viewports[id]?.transition?.confirmPin(pin)
    }

    /// A hand still on the trackpad holds the cover: a driven viewport is always settled and the
    /// lift's teleport completes the landing, so otherwise the cover would dissolve whenever the
    /// fingers paused.
    public func isReadyToClose(on id: MonitorId, holding contents: MonitorContents,
                               hand: TrackpadScroll) -> Bool {
        guard let t = transition(of: id), !hand.holds(id) else { return false }
        return t.phase == .covered && t.landingComplete && isSettled(on: id, holding: contents)
    }

    /// A window in two sessions has a layer in each.
    public func layerIds(for id: WindowId) -> [LayerId] {
        transitioningMonitors.compactMap { transition(of: $0)?.layerId(for: id) }
    }

    private mutating func mintLayerId() -> LayerId {
        defer { nextLayerRaw += 1 }
        return LayerId(nextLayerRaw)
    }
}
