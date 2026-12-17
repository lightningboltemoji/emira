import Foundation

// What AX and `NSWorkspace` report, with nothing that involves a choice: that's the reducer's. An app
// is its `bundleId` (an unbundled executable's path, failing that), never a pid, which assumes one
// running instance per app.

public struct WindowState: Sendable, Equatable, Codable {
    public let id: WindowId
    public let bundleId: String
    public var title: String
    public var role: WindowRole
    public var frame: Rect
    public var isMinimized: Bool

    public init(
        id: WindowId, bundleId: String, title: String, role: WindowRole,
        frame: Rect, isMinimized: Bool = false
    ) {
        self.id = id
        self.bundleId = bundleId
        self.title = title
        self.role = role
        self.frame = frame
        self.isMinimized = isMinimized
    }

    /// The role's answer, before the user's: `World.participatesInTiling` has the final one.
    public var isTileable: Bool { role.tiles && !isMinimized }
}

/// No AX attribute gives a window's minimum size, so this is what it did when asked. `wanted` is the
/// uncorrected size the layout asked for, not the literal AX request.
public struct SizeCorrection: Sendable, Equatable, Codable {
    public var wanted: Size
    public var actual: Size

    public init(wanted: Size, actual: Size) {
        self.wanted = wanted
        self.actual = actual
    }

    /// In either direction: a column's width sets where the next one begins, so an under-filled slot
    /// isn't cosmetic.
    public func width(forQuestion question: Double, tolerance: Double = Tolerance.placement) -> Double? {
        guard abs(wanted.width - question) <= tolerance else { return nil }
        return actual.width
    }

    /// In either direction, like `width(forQuestion:)`: too tall overlaps a stackmate and too short
    /// leaves a hole, and asking again is a resize the app rejects on every placement.
    public func heightBound(forQuestion question: Double,
                            tolerance: Double = Tolerance.placement) -> HeightBound? {
        guard abs(wanted.height - question) <= tolerance else { return nil }
        if actual.height > question + tolerance { return .atLeast(actual.height) }
        if actual.height < question - tolerance { return .atMost(actual.height) }
        return nil
    }
}

/// ⌘H hides every window at once, so it's one flag here rather than one on each window.
public struct AppState: Sendable, Equatable, Codable {
    public let bundleId: String
    public var isHidden: Bool

    public init(bundleId: String, isHidden: Bool = false) {
        self.bundleId = bundleId
        self.isHidden = isHidden
    }
}

public struct MonitorState: Sendable, Equatable, Codable {
    public let id: MonitorId
    public var frame: Rect
    /// Live and per display, since the Dock moves between them.
    public var struts: EdgeInsets
    /// Observed, so it's here; `setMonitors` reads the previous main from it before folding a report.
    public var isMain: Bool
    /// What macOS calls the display — the name a `[[display]]` block matches.
    public var name: String

    public init(id: MonitorId, frame: Rect, struts: EdgeInsets = .zero, isMain: Bool = false,
                name: String = "") {
        self.id = id
        self.frame = frame
        self.struts = struts
        self.isMain = isMain
        self.name = name
    }

    public var workingArea: Rect { frame.inset(by: struts) }
}

/// A column's width stack less fullscreen, since a pin already fills its band.
public struct PinPlacement: Sendable, Equatable, Codable {
    public var monitor: MonitorId
    public var side: PinSide
    public var widthPreset: Int
    public var widthOverride: PresetSize?

    public init(monitor: MonitorId, side: PinSide, widthPreset: Int = 0,
                widthOverride: PresetSize? = nil) {
        self.monitor = monitor
        self.side = side
        self.widthPreset = widthPreset
        self.widthOverride = widthOverride
    }
}

public struct World: Sendable, Equatable, Codable {
    /// Sort before iterating: dictionary order changes from run to run.
    public private(set) var windows: [WindowId: WindowState]
    public private(set) var apps: [String: AppState]
    public private(set) var monitors: [MonitorState]
    public private(set) var focusedWindow: WindowId?
    /// Not a field on `WindowState`, since it's handed whole to `LayoutMetrics` on every tick.
    public private(set) var corrections: [WindowId: SizeCorrection]
    /// A scalar rather than a `{wanted, actual}`: a floor is a fact about the window, not about the
    /// slot, which changes whenever the park run renumbers.
    public private(set) var parkFloors: [WindowId: Double]
    public private(set) var refusedFrames: [WindowId: Rect]
    /// Placement records its target optimistically, and a timed-out write usually can't be read back,
    /// so without this the guess would stand and `Engine.isAlreadyPlaced` would skip the window for good.
    public private(set) var unverified: Set<WindowId>
    /// Each with the displays the move touches: where the window stood and where it was sent.
    public private(set) var inFlight: [WindowId: Set<MonitorId>]
    /// Recorded rather than derived: during a capture head the layout can change with no real window
    /// moving.
    public private(set) var placedOnScreen: Set<WindowId>
    public private(set) var parkedSlots: [WindowId: Rect] = [:]
    /// A subset of `parkedSlots`.
    public private(set) var peeks: [WindowId: PeekBinding] = [:]
    /// Not a field on `WindowState`: `insert` rebuilds that, and the user's answer outlives a re-scan.
    /// Absent follows the role.
    public private(set) var floating: [WindowId: Bool]
    /// At most one window per display and side; `setPin` is the only writer.
    public private(set) var pins: [WindowId: PinPlacement]
    /// The only record of which window a drawer holds, so a window's drawer is derived, never stored on
    /// it. A name holds one window and a window one name, which `setDrawer` keeps.
    public private(set) var drawers: [String: WindowId] = [:]
    /// The window each float opened out of, which is what makes a dialog part of a drawer. Dropped with
    /// either window.
    public private(set) var openers: [WindowId: WindowId] = [:]
    /// Where the user was working, which outlives the `nil` `focusedWindow` passes through when an app
    /// focuses a new window before emira adopts it. A new column opens beside it.
    public private(set) var lastTiledFocus: WindowId?
    /// The same, floats included. What an arrival is measured against.
    public private(set) var lastFocus: WindowId?
    /// All emira knows about stacking, derived rather than read: asking the window server is a
    /// `CGWindowListCopyWindowInfo`, which blocks for as long as another app's animation runs.
    public private(set) var focusedAt: [WindowId: Int] = [:]
    /// Ordered out or fully transparent while alive. Nothing announces it, so it's read
    /// (`Event.windowShown`).
    public private(set) var unshown: Set<WindowId> = []
    /// Read (`Event.windowFullScreen`), since macOS announces neither edge of it.
    public private(set) var fullScreen: Set<WindowId> = []
    /// Never reset, so two windows never share a rank.
    private var focusClock = 0

    public init() {
        self.windows = [:]
        self.apps = [:]
        self.monitors = []
        self.focusedWindow = nil
        self.corrections = [:]
        self.parkFloors = [:]
        self.refusedFrames = [:]
        self.unverified = []
        self.inFlight = [:]
        self.placedOnScreen = []
        self.floating = [:]
        self.pins = [:]
        self.lastTiledFocus = nil
        self.lastFocus = nil
    }

    // Mutators (each folds exactly one truth-plane Event; all are total)

    /// A repeat id overwrites. `isMinimized` is carried through, since launch meets windows already in
    /// the Dock.
    public mutating func insert(_ snapshot: WindowSnapshot) {
        windows[snapshot.id] = WindowState(
            id: snapshot.id, bundleId: snapshot.bundleId, title: snapshot.title,
            role: snapshot.role, frame: snapshot.frame, isMinimized: snapshot.isMinimized)
        if apps[snapshot.bundleId] == nil {
            apps[snapshot.bundleId] = AppState(bundleId: snapshot.bundleId)
        }
    }

    public mutating func remove(_ id: WindowId) {
        guard let window = windows.removeValue(forKey: id) else { return }
        if focusedWindow == id { focusedWindow = nil }
        corrections[id] = nil
        parkFloors[id] = nil
        refusedFrames[id] = nil
        unverified.remove(id)
        inFlight[id] = nil
        placedOnScreen.remove(id)
        parkedSlots[id] = nil
        peeks[id] = nil
        floating[id] = nil
        pins[id] = nil
        drawers = drawers.filter { $0.value != id }
        openers[id] = nil
        openers = openers.filter { $0.value != id }
        focusedAt[id] = nil
        unshown.remove(id)
        fullScreen.remove(id)
        pruneTiledFocus()
        if lastFocus == id { lastFocus = nil }
        if !windows.values.contains(where: { $0.bundleId == window.bundleId }) {
            apps[window.bundleId] = nil
        }
    }

    /// Also takes `Engine.writeTruthPlane`'s optimistic write; either is the freshest answer, so it
    /// clears `unverified`.
    public mutating func updateFrame(_ id: WindowId, to frame: Rect) {
        guard windows[id] != nil else { return }
        windows[id]?.frame = frame
        unverified.remove(id)
    }

    /// Internal, since only `Engine.writeTruthPlane` places real windows; every other mutator folds an
    /// `Event` the shell can construct. Replaced wholesale: a pass places every managed window.
    mutating func notePlaced(onScreen ids: Set<WindowId>, parked: [WindowId: Rect],
                             peeking: [WindowId: PeekBinding] = [:]) {
        placedOnScreen = ids
        parkedSlots = parked
        peeks = peeking
    }

    mutating func noteWrite(_ id: WindowId, to target: Rect) {
        guard let from = windows[id]?.frame else { return }
        let touched = monitors.filter { $0.frame.intersects(from) || $0.frame.intersects(target) }
        inFlight[id, default: []].formUnion(touched.map(\.id))
        updateFrame(id, to: target)
    }

    public mutating func noteLanded(_ id: WindowId) {
        inFlight[id] = nil
    }

    public func hasWritesInFlight(on monitor: MonitorId) -> Bool {
        inFlight.values.contains { $0.contains(monitor) }
    }

    public mutating func markUnverified(_ id: WindowId) {
        guard windows[id] != nil else { return }
        unverified.insert(id)
    }

    public mutating func noteCorrection(_ id: WindowId, wanted: Size, actual: Size) {
        guard windows[id] != nil else { return }
        corrections[id] = SizeCorrection(wanted: wanted, actual: actual)
    }

    /// Last writer wins, which is monotone in practice: a window only ever answers by showing more of
    /// itself.
    public mutating func noteParkFloor(_ id: WindowId, chrome: Double) {
        guard windows[id] != nil else { return }
        parkFloors[id] = chrome
    }

    public mutating func noteRefusedFrame(_ id: WindowId, _ frame: Rect) {
        guard windows[id] != nil else { return }
        refusedFrames[id] = frame
    }

    /// For the resize verbs only: a window's limits usually depend on what it's showing, so a resize
    /// asks afresh, and a scroll mustn't.
    public mutating func forgetCorrections(of ids: [WindowId]) {
        for id in ids { corrections[id] = nil }
    }

    public mutating func setFocus(_ id: WindowId?) {
        let previous = focusedWindow
        focusedWindow = id
        if let id { lastFocus = id }
        if let id, participatesInTiling(id) { lastTiledFocus = id }
        // Floats too: a float taking focus is what puts it back on top. Only on a real move: the echo
        // of our own `.focus` raises nothing and must leave `World` unchanged.
        if let id, id != previous, windows[id] != nil {
            focusClock += 1
            focusedAt[id] = focusClock
        }
    }

    /// Only windows on screen on `monitor`: a departure can't hand focus to one in the Dock, scrolled
    /// away, or on another screen.
    public func lastFocusedOnScreen(on monitor: MonitorId?) -> WindowId? {
        guard let monitor else { return nil }
        return focusedAt
            .filter { id, _ in
                guard isOnScreen(id), let frame = shownFrame(of: id) else { return false }
                return self.monitor(drawing: frame) == monitor
            }
            .max { $0.value < $1.value }?.key
    }

    /// For a window carrying focus off the layout, leaving its place behind.
    public mutating func noteTiledFocus(_ id: WindowId) {
        guard participatesInTiling(id) else { return }
        lastTiledFocus = id
    }

    /// The stacking half of `setFocus` alone, for orderings the core decides (a pin's fence, a gated
    /// focus paid out), so neither waits on two apps' notifications.
    public mutating func noteActivation(_ id: WindowId) {
        guard windows[id] != nil else { return }
        focusClock += 1
        focusedAt[id] = focusClock
    }

    /// Called by every mutator that can untile a window.
    private mutating func pruneTiledFocus() {
        guard let id = lastTiledFocus, !participatesInTiling(id) else { return }
        lastTiledFocus = nil
    }

    public mutating func setShown(_ id: WindowId, _ shown: Bool) {
        guard windows[id] != nil else { return }
        if shown { unshown.remove(id) } else { unshown.insert(id) }
    }

    public mutating func setFullScreen(_ id: WindowId, _ on: Bool) {
        guard windows[id] != nil else { return }
        if on { fullScreen.insert(id) } else { fullScreen.remove(id) }
        pruneTiledFocus()
    }

    /// Also the ⌘H pair, window by window, so one already in the Dock stays there.
    public mutating func setMinimized(_ id: WindowId, _ minimized: Bool) {
        windows[id]?.isMinimized = minimized
        pruneTiledFocus()
    }

    public mutating func setAppHidden(_ bundleId: String, _ hidden: Bool) {
        apps[bundleId]?.isHidden = hidden
        pruneTiledFocus()
    }

    public mutating func setMonitors(_ infos: [MonitorInfo]) {
        let existing = Dictionary(monitors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        monitors = infos.map { info in
            var record = existing[info.id] ?? MonitorState(id: info.id, frame: info.frame)
            record.frame = info.frame
            record.struts = info.struts
            record.isMain = info.isMain
            record.name = info.name
            return record
        }
    }

    /// Read before `setMonitors` folds a new report, which is how a change of main is detected.
    public var mainMonitor: MonitorId? { monitors.first(where: \.isMain)?.id }

    public func monitor(_ id: MonitorId) -> MonitorState? {
        monitors.first { $0.id == id }
    }

    /// The full frame, not the working area: a pointer in the menu bar is still on that display.
    public func monitor(at point: Point) -> MonitorId? {
        monitors.first { $0.frame.contains(point) }?.id
    }

    /// Not the display under the window's centre, which can be in a gap between screens or on the
    /// smaller one.
    public func monitor(drawing frame: Rect) -> MonitorId? {
        frame.largestShare(among: monitors.map(\.frame)).map { monitors[$0].id }
    }

    // Derived views

    public func participatesInTiling(_ id: WindowId) -> Bool {
        guard let window = windows[id], !window.isMinimized, !isFloating(id), !isPinned(id),
              drawer(holding: id) == nil else {
            return false
        }
        return !isAppHidden(of: id)
    }

    public func isAppHidden(of id: WindowId) -> Bool {
        guard let window = windows[id] else { return false }
        return apps[window.bundleId]?.isHidden ?? false
    }

    /// A drawer's window isn't, whatever its role: emira places it.
    public func isFloating(_ id: WindowId) -> Bool {
        guard let window = windows[id], drawer(holding: id) == nil else { return false }
        return floating[id] ?? !window.role.tiles
    }

    /// An explicit `true` comes only from `Command.float` or a rule; a role that doesn't tile leaves
    /// `floating` empty.
    public func isFloatedByChoice(_ id: WindowId) -> Bool {
        windows[id] != nil && floating[id] == true
    }

    /// Untiled and off screen are different sets. For a window emira places, the last pass's decision
    /// (`placedOnScreen`), not one re-derived from a viewport that describes where the strip is going.
    public func isOnScreen(_ id: WindowId) -> Bool {
        guard let window = windows[id] else { return false }
        guard !window.isMinimized, !isAppHidden(of: id), !fullScreen.contains(id) else { return false }
        // A window emira does not place is wherever its app put it, which is in view — unless the app
        // has stopped drawing it without closing it, which only the window server can say.
        guard participatesInTiling(id) || drawer(holding: id) != nil else { return !unshown.contains(id) }
        return placedOnScreen.contains(id) || peeks[id] != nil
    }

    /// Where the user sees `id`: the part of a peek its display shows, or else the window's own frame.
    public func shownFrame(of id: WindowId) -> Rect? {
        guard let peek = peeks[id] else { return windows[id]?.frame }
        return monitor(peek.monitor).flatMap { peek.frame.intersection($0.frame) }
    }

    /// Floats before tiled windows, and only windows on screen, so a nub under a hot corner can't
    /// catch a stray sweep. An unmanaged window over a tiled one still resolves to the tiled one. One
    /// pass and a lazy `StackOrder`: this runs at the refresh rate.
    public func window(at point: Point) -> WindowId? {
        var order: StackOrder?
        func isInFront(_ candidate: WindowId, of incumbent: WindowId?) -> Bool {
            guard let incumbent else { return true }
            let stack = order ?? StackOrder(self)
            order = stack
            if stack.isInFront(candidate, of: incumbent) { return true }
            if stack.isInFront(incumbent, of: candidate) { return false }
            return candidate < incumbent
        }

        var float: WindowId?
        var tiled: WindowId?
        for window in windows.values where isOnScreen(window.id) {
            let id = window.id
            // A peek's window is parked: what the pointer can be over is the part its picture shows.
            guard (peeks[id] == nil ? window.frame : shownFrame(of: id))?.contains(point) == true
            else { continue }
            // An open drawer stands over the strip, and its dialogs over it, as floats do.
            if isFloating(id) || drawer(holding: id) != nil {
                if isInFront(id, of: float) { float = id }
            } else if isInFront(id, of: tiled) {
                tiled = id
            }
        }
        return float ?? tiled
    }

    /// Stored even when it agrees with the role: a role can change under us (a full-screen Safari
    /// window reports `AXDialog`), and the user's answer outranks it.
    public mutating func setFloating(_ id: WindowId, _ isFloating: Bool) {
        guard windows[id] != nil else { return }
        floating[id] = isFloating
        // Floating and pinned are exclusive: both mean untiled. Either answer takes a window out of its
        // drawer: the user has said what it is.
        if isFloating { pins[id] = nil }
        clearDrawer(of: id)
        pruneTiledFocus()
    }

    // Pinning (a window the display holds, on no workspace at all)

    /// The hot read, which is why `pins` is keyed by window rather than by side.
    public func isPinned(_ id: WindowId) -> Bool { pins[id] != nil }

    public func pinned(on monitor: MonitorId, _ side: PinSide) -> WindowId? {
        pins.first { $0.value.monitor == monitor && $0.value.side == side }?.key
    }

    public func pinBands(on monitor: MonitorId) -> [PinSide: PinBand] {
        var bands: [PinSide: PinBand] = [:]
        for (id, pin) in pins where pin.monitor == monitor {
            bands[pin.side] = PinBand(window: id, widthPreset: pin.widthPreset,
                                      widthOverride: pin.widthOverride)
        }
        return bands
    }

    /// Evicts whatever held that side and clears any float: the one writer, so both exclusions hold.
    public mutating func setPin(_ id: WindowId, on monitor: MonitorId, side: PinSide,
                                widthPreset: Int = 0, widthOverride: PresetSize? = nil) {
        guard windows[id] != nil else { return }
        if let held = pinned(on: monitor, side), held != id { pins[held] = nil }
        floating[id] = nil
        clearDrawer(of: id)
        pins[id] = PinPlacement(monitor: monitor, side: side, widthPreset: widthPreset,
                                widthOverride: widthOverride)
        pruneTiledFocus()
    }

    public mutating func clearPin(_ id: WindowId) { pins[id] = nil }

    public mutating func setPinWidth(_ id: WindowId, preset: Int, override: PresetSize?) {
        guard pins[id] != nil else { return }
        pins[id]?.widthPreset = preset
        pins[id]?.widthOverride = override
    }

    /// With nothing attached the records wait: nothing is placed until a display arrives and this runs
    /// again.
    public mutating func rehomePins(attached: Set<MonitorId>, onto monitor: MonitorId?) {
        let stranded = pins.filter { !attached.contains($0.value.monitor) }
        guard let monitor, !stranded.isEmpty else { return }
        for (id, pin) in stranded.sorted(by: { $0.key < $1.key }) {
            setPin(id, on: monitor, side: pin.side, widthPreset: pin.widthPreset,
                   widthOverride: pin.widthOverride)
        }
    }

    // Drawers (a window held off every workspace, shown on demand)

    public func drawer(holding id: WindowId) -> String? {
        drawers.first { $0.value == id }?.key
    }

    /// Evicts the occupant, clears any float or pin, and takes the window out of any other drawer: the
    /// one writer, so every exclusion holds. Returns the evicted window.
    @discardableResult
    public mutating func setDrawer(_ name: String, _ id: WindowId) -> WindowId? {
        guard windows[id] != nil else { return nil }
        let evicted = drawers[name].flatMap { $0 == id ? nil : $0 }
        clearDrawer(of: id)
        floating[id] = nil
        pins[id] = nil
        drawers[name] = id
        pruneTiledFocus()
        return evicted
    }

    public mutating func clearDrawer(of id: WindowId) {
        guard let name = drawer(holding: id) else { return }
        drawers[name] = nil
    }

    /// Only for a window that doesn't tile: nothing reads the opener of one that does.
    public mutating func noteOpener(_ id: WindowId, openedOutOf anchor: WindowId) {
        guard windows[id] != nil, windows[anchor] != nil, id != anchor else { return }
        openers[id] = anchor
    }

    /// Through floats opened out of floats, so a dialog's own dialog belongs where its parent does.
    /// Bounded, though a window only ever opens out of one older than itself.
    public func opened(_ id: WindowId, outOf ancestor: WindowId) -> Bool {
        var current = id
        for _ in 0..<8 {
            if current == ancestor { return true }
            guard let parent = openers[current] else { return false }
            current = parent
        }
        return false
    }

    public var tiledWindowIds: [WindowId] {
        windows.keys.filter(participatesInTiling).sorted()
    }

    /// In the Dock or behind ⌘H: off screen and coming back.
    public var awayWindowIds: Set<WindowId> {
        Set(windows.values.filter { $0.isMinimized || isAppHidden(of: $0.id) }.map(\.id))
    }

    public func windowIds(inApp bundleId: String) -> [WindowId] {
        windows.values.filter { $0.bundleId == bundleId }.map(\.id).sorted()
    }

    public var focusedWindowState: WindowState? {
        focusedWindow.flatMap { windows[$0] }
    }
}
