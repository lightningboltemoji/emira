import AppKit
import EmiraCore

@MainActor
public protocol ScrimPlane: AnyObject {
    /// `moving` names the windows whose reported place the window server may not have caught up with.
    func setScrims(_ bindings: [ScrimBinding], on monitor: MonitorId, change: ScrimChange,
                   moving: Set<WindowId>)

    func setTarp(_ tarp: Tarp?, on monitor: MonitorId)

    /// From the raise until the dismissal begins.
    func setCovered(_ covered: Bool, on monitor: MonitorId)

    /// `false` while a full-screen window's Space is in front.
    func setDesktopShown(_ shown: Bool, on monitor: MonitorId)
}

/// Without a Screen Recording grant.
@MainActor
public final class NoScrims: ScrimPlane {
    public init() {}
    public func setScrims(_ bindings: [ScrimBinding], on monitor: MonitorId, change: ScrimChange,
                          moving: Set<WindowId>) {}
    public func setTarp(_ tarp: Tarp?, on monitor: MonitorId) {}
    public func setCovered(_ covered: Bool, on monitor: MonitorId) {}
    public func setDesktopShown(_ shown: Bool, on monitor: MonitorId) {}
}

public struct StackedWindow: Equatable, Sendable {
    public let number: CGWindowID
    /// Core coordinates.
    public let frame: Rect

    public init(number: CGWindowID, frame: Rect) {
        self.number = number
        self.frame = frame
    }

    /// Front to back: only the on-screen list is in z-order, and it's the only public place that order
    /// exists. Layer 0 alone: anything above composites over the scrim, and anything below is in the
    /// photograph.
    public static func current() -> [StackedWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return raw.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > WindowListEntry.invisibleAlpha,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return StackedWindow(number: number,
                                 frame: Rect(x: Double(rect.minX), y: Double(rect.minY),
                                             width: Double(rect.width), height: Double(rect.height)))
        }
    }
}

@MainActor
public protocol DesktopFilmer: AnyObject {
    /// A `nil` radius asks for no veiled photograph, and a `nil` strip (display-local points) for no
    /// strip; either answers `nil` where it couldn't be taken.
    func film(desktopOf monitor: MonitorId, blurredBy radius: Double?, keeping strip: Rect?,
              then: @escaping @MainActor (DesktopFilm) -> Void)
}

/// A scrim's photograph is frosted and shaded for its blend; a tarp's strip is the desktop as it is.
public struct DesktopFilm {
    public let veiled: CGImage?
    public let strip: CGImage?

    public init(veiled: CGImage?, strip: CGImage?) {
        self.veiled = veiled
        self.strip = strip
    }
}

@MainActor
public final class Scrims: ScrimPlane {

    static let desktopMaxAge: TimeInterval = 2

    static let settleInterval: TimeInterval = 1.0 / 60
    static let settleQuiet = 4
    static let settleLimit: TimeInterval = 0.4

    static let returnLimit: TimeInterval = 1.5

    /// `arrivalQuiet` (~150 ms) outlasts a window's open animation holding at its overshoot.
    static let arrivalInterval: TimeInterval = 1.0 / 120
    static let arrivalQuiet = 18
    static let arrivalLimit = 120

    /// A wrong guess costs a corner-sized triangle of the window's shadow veiled, or of the window left
    /// unveiled.
    static let fallbackCornerRadius: Double = 12

    private let build: @MainActor (Rect, CGFloat, ScreenGeometry) -> any ScrimSurface
    private let buildTarp: @MainActor (Rect, CGFloat, ScreenGeometry) -> any TarpSurface
    private let filmer: any DesktopFilmer
    private let identify: @MainActor (CGWindowID) -> WindowId?
    private let standIn: @MainActor (CGWindowID) -> (window: WindowId, frame: Rect)?
    /// Numbers management has let go of that the glass may still be showing.
    private let departed: @MainActor () -> Set<CGWindowID>
    private let corner: @MainActor (WindowId?, CGWindowID) -> CornerReading?
    private let stack: @MainActor () -> [StackedWindow]
    private var geometry = ScreenGeometry(flipHeight: 0)
    private let scheduler: any DelayScheduler

    /// A window-list read then waits on our own commit, so an arrival watch skips it.
    public var isPainting: @MainActor () -> Bool = { false }

    /// A slow app moves whenever it gets to it, so a watch can't take a quiet reading to mean the
    /// window has finished.
    public var isWriting: @MainActor () -> Bool = { false }

    /// With every cut: the windows outlined without a corner read at rest, and every number on screen.
    public var surveyCorners: @MainActor (_ guessed: [CGWindowID], _ onScreen: Set<CGWindowID>) -> Void
        = { _, _ in }

    private var surfaces: [MonitorId: any ScrimSurface] = [:]
    private var frames: [MonitorId: Rect] = [:]
    private var scales: [MonitorId: CGFloat] = [:]
    private var filmedAt: [MonitorId: Date] = [:]
    private var photographs: [MonitorId: CGImage] = [:]
    /// Answered or not. A photograph never asked for is missing rather than stale (a tarp's film can be
    /// the first), so it isn't paced like one that failed.
    private var veiledAsked: Set<MonitorId> = []
    private var filmGeneration: [MonitorId: Int] = [:]
    /// Behind a full-screen Space until the scrim is on the active Space again. These hold their
    /// photograph and masks: a film would be black, and a reading is of another Space.
    private var unshown: Set<MonitorId> = []
    /// Turned away while out of sight; taken when the desktop is back, past the throttle.
    private var owed: Set<MonitorId> = []
    private var returnGeneration: [MonitorId: Int] = [:]

    /// Held by the plane, not the filmer: the plane is what a change makes stale.
    private var blur: Double = 0

    /// Re-applied when the displays change, which the core doesn't re-emit a set for.
    private var current: [MonitorId: [ScrimBinding]] = [:]

    /// The core's intent with the window server's answer folded in, for `veil(of:)`.
    private var applied: [MonitorId: [WindowId: Double]] = [:]

    private var painted: [MonitorId: [ScrimVeil]] = [:]
    /// The mask held while out of sight: a window going full screen grows over its neighbours before
    /// anything says why, and the desktop comes back as it left.
    private var steady: [MonitorId: [ScrimVeil]] = [:]

    private var tarps: [MonitorId: Tarp] = [:]
    private var tarpSurfaces: [MonitorId: any TarpSurface] = [:]
    private var strips: [MonitorId: Rect] = [:]
    private var stripPhotographs: [MonitorId: CGImage] = [:]
    private var paintedTarps: [MonitorId: TarpCut] = [:]
    /// So a tarp waiting on a film in flight doesn't ask twice.
    private var filmingStrip: [MonitorId: Rect] = [:]
    private var settleGeneration: [MonitorId: Int] = [:]
    private var watches: [MonitorId: (quiet: Int, deadline: Date)] = [:]

    /// Each window named `moving`, at the frame the window server still reported for it, until a reading
    /// changes it. A pane at its stale frame declines nothing: it isn't where the mask would put it.
    private var stale: [MonitorId: [WindowId: Rect]] = [:]
    private var naming: [MonitorId: Set<WindowId>] = [:]
    private var arrivalGeneration = 0
    /// A set there is cut once and watched only when the cover lifts.
    private var covered: Set<MonitorId> = []

    public init(filmer: any DesktopFilmer,
                identify: @escaping @MainActor (CGWindowID) -> WindowId?,
                standIn: @escaping @MainActor (CGWindowID) -> (window: WindowId, frame: Rect)?
                    = { _ in nil },
                departed: @escaping @MainActor () -> Set<CGWindowID> = { [] },
                corner: @escaping @MainActor (WindowId?, CGWindowID) -> CornerReading? = { _, _ in nil },
                stack: @escaping @MainActor () -> [StackedWindow] = StackedWindow.current,
                scheduler: any DelayScheduler = DispatchScheduler(),
                build: @escaping @MainActor (Rect, CGFloat, ScreenGeometry) -> any ScrimSurface
                    = { ScrimWindow(display: $0, scale: $1, geometry: $2) },
                buildTarp: @escaping @MainActor (Rect, CGFloat, ScreenGeometry) -> any TarpSurface
                    = { TarpWindow(strip: $0, scale: $1, geometry: $2) }) {
        self.scheduler = scheduler
        self.buildTarp = buildTarp
        self.filmer = filmer
        self.identify = identify
        self.standIn = standIn
        self.departed = departed
        self.corner = corner
        self.stack = stack
        self.build = build
    }

    public func setDisplays(_ displays: [(monitor: MonitorId, frame: Rect, scale: CGFloat)],
                            geometry: ScreenGeometry) {
        retireAll()
        self.geometry = geometry
        for display in displays {
            surfaces[display.monitor] = build(display.frame, display.scale, geometry)
            frames[display.monitor] = display.frame
            scales[display.monitor] = display.scale
            if wantsPhotograph(display.monitor) { refilm(display.monitor) }
            // A new surface holds no mask, so there is nothing for its set to dissolve from.
            apply(current[display.monitor] ?? [], on: display.monitor, change: .cut)
            if let tarp = tarps[display.monitor] { setTarp(tarp, on: display.monitor) }
        }
    }

    public func setScrims(_ bindings: [ScrimBinding], on monitor: MonitorId, change: ScrimChange,
                          moving: Set<WindowId>) {
        current[monitor] = bindings
        naming[monitor] = moving
        // The first set is what makes a photograph worth taking. Until it lands, the surface cuts its
        // shapes off the glass, so the film arrives behind a mask already in place.
        if photographs[monitor] == nil, !bindings.isEmpty {
            veiledAsked.contains(monitor) ? refilmIfStale(monitor) : refilm(monitor)
        }
        apply(bindings, on: monitor, change: change)
    }

    public func setTarp(_ tarp: Tarp?, on monitor: MonitorId) {
        tarps[monitor] = tarp
        guard let tarp, let display = frames[monitor], let scale = scales[monitor] else {
            paintedTarps[monitor] = nil
            tarpSurfaces[monitor]?.setCut(nil)
            return
        }
        // The strip runs from just inside the lot's edge to the display's, the whole height of it: a
        // nub hugs the lot, and its body hangs on past it to the display's edge.
        let left = max((tarp.lot.maxX - TarpWindow.band).rounded(.down), display.minX)
        let strip = Rect(x: left, y: display.minY, width: display.maxX - left, height: display.height)
        if strips[monitor] != strip {
            tarpSurfaces[monitor]?.retire()
            tarpSurfaces[monitor] = buildTarp(strip, scale, geometry)
            strips[monitor] = strip
            stripPhotographs[monitor] = nil
            paintedTarps[monitor] = nil
        }
        // A strip with no photograph is one known to be missing, not suspected stale: no throttle.
        if stripPhotographs[monitor] == nil, filmingStrip[monitor] != strip { refilm(monitor) }
        paint(monitor, change: .cut)
        if !covered.contains(monitor) { watch(monitor) }
    }

    public func setCovered(_ isCovered: Bool, on monitor: MonitorId) {
        guard isCovered else {
            covered.remove(monitor)
            // A tarp cut under the cover was cut while the parks were still landing: cut it again before
            // the fade reveals a nub.
            if tarps[monitor] != nil { paint(monitor, change: .cut) }
            // What moved under the cover is settled by now, or settling; one watch finds out which.
            if isActive(monitor) { watch(monitor) }
            return
        }
        covered.insert(monitor)
        settleGeneration[monitor, default: 0] &+= 1        // a watch in flight would read every frame
        watches[monitor] = nil
    }

    public func setDesktopShown(_ shown: Bool, on monitor: MonitorId) {
        returnGeneration[monitor, default: 0] &+= 1
        guard !shown else {
            guard unshown.contains(monitor) else { return }
            awaitReturn(monitor, generation: returnGeneration[monitor] ?? 0,
                        until: Date().addingTimeInterval(Self.returnLimit))
            return
        }
        guard unshown.insert(monitor).inserted else { return }
        settleGeneration[monitor, default: 0] &+= 1        // a watch in flight would read the wrong Space
        watches[monitor] = nil
        if let held = steady[monitor], held != painted[monitor], let surface = surfaces[monitor] {
            painted[monitor] = held
            surface.setVeils(held, change: .cut)
        }
        // A film in flight may catch the desktop going, and what is under it may change before it is back.
        filmGeneration[monitor, default: 0] &+= 1
        filmingStrip[monitor] = nil
        owed.insert(monitor)
    }

    /// The core says the desktop is back before macOS shows it: until then the window server lists none
    /// of its windows, and for a few frames after it still has the returning one at full-screen size.
    private func awaitReturn(_ monitor: MonitorId, generation: Int, until deadline: Date,
                             after previous: [StackedWindow]? = nil, quiet: Int = 0) {
        guard returnGeneration[monitor] == generation, unshown.contains(monitor) else { return }
        guard Date() < deadline, let surface = surfaces[monitor] else { return reveal(monitor) }
        var previous = previous
        var quiet = quiet
        if surface.isOnActiveSpace, !isPainting() {
            let reading = stack()
            quiet = reading == previous ? quiet + 1 : 0
            previous = reading
            if quiet >= Self.settleQuiet { return reveal(monitor, against: reading) }
        }
        scheduler.schedule(after: Self.settleInterval) { [weak self] in
            self?.awaitReturn(monitor, generation: generation, until: deadline, after: previous, quiet: quiet)
        }
    }

    private func reveal(_ monitor: MonitorId, against reading: [StackedWindow]? = nil) {
        unshown.remove(monitor)
        if isActive(monitor), !covered.contains(monitor) {
            paint(monitor, change: .cut, against: reading)
            watch(monitor)
        }
        if owed.contains(monitor), wantsPhotograph(monitor) { refilm(monitor) }
    }

    /// Refilms at once, past the throttle: the blur is baked in, so the standing photograph is known
    /// wrong.
    public func setBlur(_ radius: Double) {
        guard radius != blur else { return }
        blur = radius
        for monitor in surfaces.keys where wantsPhotograph(monitor) { refilm(monitor) }
    }

    public func retireAll() {
        for (monitor, surface) in surfaces {
            surface.retire()
            filmGeneration[monitor, default: 0] &+= 1
        }
        for surface in tarpSurfaces.values { surface.retire() }
        tarpSurfaces.removeAll()
        strips.removeAll()
        stripPhotographs.removeAll()
        paintedTarps.removeAll()
        filmingStrip.removeAll()
        surfaces.removeAll()
        frames.removeAll()
        scales.removeAll()
        filmedAt.removeAll()
        owed.removeAll()
        photographs.removeAll()
        veiledAsked.removeAll()
        applied.removeAll()
        painted.removeAll()
        steady.removeAll()
        stale.removeAll()
        naming.removeAll()
        watches.removeAll()
    }

    /// For a window emira never placed leaving the glass or arriving on it, which nothing in the core
    /// reports.
    public func recut() {
        for monitor in surfaces.keys.sorted() where isActive(monitor) { cutAndWatch(monitor) }
    }

    /// A cut that changed the mask is watched like a set's, so `steady` takes it once the reading
    /// stands still.
    private func cutAndWatch(_ monitor: MonitorId) {
        guard paint(monitor, change: .cut), watches[monitor] == nil, isActive(monitor),
              !covered.contains(monitor), !unshown.contains(monitor) else { return }
        watch(monitor)
    }

    /// A display already watched starts its quiet over rather than a new watch: reports outrun
    /// readings, and a restart per report would never read.
    public func expectMovement() {
        for monitor in surfaces.keys.sorted()
        where isActive(monitor) && !covered.contains(monitor) && !unshown.contains(monitor) {
            guard watches[monitor] != nil else { watch(monitor); continue }
            watches[monitor] = (0, Date().addingTimeInterval(Self.settleLimit))
        }
    }

    public func expectArrival() {
        guard surfaces.keys.contains(where: isActive) else { return }
        arrivalGeneration &+= 1
        let mine = arrivalGeneration
        func again(after previous: [StackedWindow]?, moved: Bool, quiet: Int, left: Int) {
            guard left > 1 else { return }
            scheduler.schedule(after: Self.arrivalInterval) { [weak self] in
                guard let self, arrivalGeneration == mine else { return }
                read(after: previous, moved: moved, quiet: quiet, left: left - 1)
            }
        }
        func read(after previous: [StackedWindow]?, moved: Bool, quiet: Int, left: Int) {
            // Mid-frame the reading is skipped, not waited for: it still spends one of `left`.
            guard !isPainting() else { return again(after: previous, moved: moved, quiet: quiet, left: left) }
            let reading = stack()
            for monitor in surfaces.keys.sorted() where isActive(monitor) {
                paint(monitor, change: .cut, against: reading)
            }
            // Quiet counts only once something has moved: before that the newcomer is still on its way.
            let changed = previous.map { $0 != reading } ?? false
            let moved = moved || changed
            let quiet = changed || !moved ? 0 : quiet + 1
            guard quiet < Self.arrivalQuiet else {
                for monitor in surfaces.keys where isActive(monitor) { steady[monitor] = painted[monitor] }
                return
            }
            again(after: reading, moved: moved, quiet: quiet, left: left)
        }
        read(after: nil, moved: false, quiet: 0, left: Self.arrivalLimit)
    }

    public func cornersMeasured() {
        for monitor in surfaces.keys.sorted() where current[monitor]?.isEmpty == false { cutAndWatch(monitor) }
    }

    /// Throttled, so a burst of transitions costs one photograph.
    public func desktopMayHaveChanged() {
        for monitor in surfaces.keys where wantsPhotograph(monitor) { refilmIfStale(monitor) }
    }

    /// Sticky once taken: the core empties the set for the length of a drag, and a window put down has
    /// to find the backdrop standing. So a setting turned off mid-session leaves one photograph per
    /// display, never refreshed.
    private func wantsVeiled(_ monitor: MonitorId) -> Bool {
        current[monitor]?.isEmpty == false || photographs[monitor] != nil
    }

    private func wantsPhotograph(_ monitor: MonitorId) -> Bool {
        wantsVeiled(monitor) || tarps[monitor] != nil
    }

    private func isActive(_ monitor: MonitorId) -> Bool {
        current[monitor]?.isEmpty == false || tarps[monitor] != nil
    }

    public var concealedNumbers: Set<CGWindowID> {
        paintedTarps.values.reduce(into: []) { $0.formUnion($1.concealed) }
    }

    /// The throttle paces a desktop suspected stale; one known wrong (`owed`) goes around it.
    private func refilmIfStale(_ monitor: MonitorId) {
        guard owed.contains(monitor)
                || Date().timeIntervalSince(filmedAt[monitor] ?? .distantPast) >= Self.desktopMaxAge
        else { return }
        refilm(monitor)
    }

    private func refilm(_ monitor: MonitorId) {
        // `setScrims` can name a display before its surface is built.
        guard surfaces[monitor] != nil, let display = frames[monitor] else { return }
        guard !unshown.contains(monitor) else {
            owed.insert(monitor)
            return
        }
        owed.remove(monitor)
        filmedAt[monitor] = Date()
        filmGeneration[monitor, default: 0] &+= 1
        let mine = filmGeneration[monitor] ?? 0
        let strip = tarps[monitor] != nil ? strips[monitor] : nil
        filmingStrip[monitor] = strip
        let veiled = wantsVeiled(monitor)
        if veiled { veiledAsked.insert(monitor) }
        filmer.film(desktopOf: monitor, blurredBy: veiled ? blur : nil,
                    keeping: strip?.offsetBy(dx: -display.minX, dy: -display.minY)) { [weak self] film in
            guard let self, self.filmGeneration[monitor] == mine else { return }
            self.filmingStrip[monitor] = nil
            // A failed film leaves the standing photograph alone: an old desktop is a better backdrop
            // than none. It still counts against the throttle, or a desktop that can't be filmed at all
            // is asked again at every cover and every set.
            if let image = film.veiled {
                self.photographs[monitor] = image
                self.surfaces[monitor]?.setDesktop(image)
            }
            if let image = film.strip, let strip, self.strips[monitor] == strip {
                self.stripPhotographs[monitor] = image
                self.tarpSurfaces[monitor]?.setDesktop(image)
            }
        }
    }

    /// Read by the cover, so the two planes keep one decision: the whole window's veil, even where the
    /// scrim declined part of it.
    public func veil(of window: WindowId) -> Double {
        applied.keys.sorted().compactMap { applied[$0]?[window] }.first ?? 0
    }

    public func backdrop(of monitor: MonitorId) -> CGImage? { photographs[monitor] }

    private func apply(_ bindings: [ScrimBinding], on monitor: MonitorId, change: ScrimChange) {
        paint(monitor, change: change)
        // Cut once even under a cover: its stand-ins draw the veils this cut decides (`veil(of:)`).
        guard isActive(monitor), !covered.contains(monitor), !unshown.contains(monitor) else { return }
        watch(monitor)
    }

    /// Answers whether what the surfaces draw changed, which tells a settling desktop from a settled
    /// one.
    @discardableResult
    private func paint(_ monitor: MonitorId, change: ScrimChange,
                       against reading: [StackedWindow]? = nil) -> Bool {
        guard surfaces[monitor] != nil, frames[monitor] != nil else { return false }
        guard !unshown.contains(monitor) else { return false }
        let stacked = isActive(monitor) ? (reading ?? stack()) : []
        let here = drawn(on: monitor, in: stacked)
        // The tarp first: what it draws over is what the veils leave out.
        let tarp = paintTarp(monitor, against: here)
        return paintVeils(monitor, change: change, against: here, of: stacked) || tarp
    }

    /// macOS draws a window only on the display holding the largest share of it.
    private func drawn(on monitor: MonitorId, in stacked: [StackedWindow]) -> [StackedWindow] {
        let order = frames.keys.sorted()
        guard let index = order.firstIndex(of: monitor) else { return [] }
        let screens = order.compactMap { frames[$0] }
        return stacked.filter { $0.frame.largestShare(among: screens) == index }
    }

    /// A departing window is a neighbour like any other here: the window server shows it until it's
    /// gone.
    private func paintTarp(_ monitor: MonitorId, against stacked: [StackedWindow]) -> Bool {
        guard let tarp = tarps[monitor], let display = frames[monitor], let strip = strips[monitor]
        else { return false }
        let identified = stacked.map { (window: identify($0.number), pane: $0) }
        let cut = TarpCut.cut(for: tarp, over: identified, on: display, within: strip,
                              corner: corner)
        guard cut != paintedTarps[monitor] else { return false }
        paintedTarps[monitor] = cut
        tarpSurfaces[monitor]?.setCut(cut)
        return true
    }

    /// `stacked` is this display's panes, `desktop` the whole reading they were taken from.
    private func paintVeils(_ monitor: MonitorId, change: ScrimChange,
                            against stacked: [StackedWindow], of desktop: [StackedWindow]) -> Bool {
        guard let surface = surfaces[monitor], let display = frames[monitor] else { return false }
        let bindings = current[monitor] ?? []
        guard !bindings.isEmpty else {
            applied[monitor] = [:]
            stale[monitor] = nil
            naming[monitor] = nil
            guard painted[monitor]?.isEmpty == false else { return false }
            painted[monitor] = []
            surface.setVeils([], change: change)
            return true
        }
        // A window management has let go of takes nothing out of anything: nothing announces the moment
        // its pixels leave the glass, so the mask that ignores it is the one that stays right. Nor does
        // a parked window the tarp draws over.
        let gone = departed().union(paintedTarps[monitor]?.concealed ?? [])
        let identified = stacked
            .filter { !gone.contains($0.number) }
            .map { pane -> (window: WindowId?, pane: StackedWindow) in
                // A peek is the column it stands for, at the column's whole frame: the display's edge
                // cuts the shape where it cuts the picture, rather than rounding a corner there.
                guard let peek = standIn(pane.number) else { return (identify(pane.number), pane) }
                return (peek.window, StackedWindow(number: pane.number, frame: peek.frame))
            }
        let cut = Self.veils(for: bindings, over: identified, on: display, geometry: geometry,
                             corner: corner, stale: staleFrames(monitor, in: identified),
                             front: desktop.first?.number)
        // Every number the server reads, departed or concealed too: an answer outlives only its number.
        surveyCorners(cut.guessed, Set(desktop.map(\.number)))
        var drawn: [WindowId: Double] = [:]
        for (window, veil) in cut.drawn where veil > 0 { drawn[window] = veil }
        applied[monitor] = drawn
        guard cut.veils != painted[monitor] else { return false }
        painted[monitor] = cut.veils
        surface.setVeils(cut.veils, change: change)
        return true
    }

    /// A name is consumed by the cut that records it, never held.
    private func staleFrames(_ monitor: MonitorId,
                             in identified: [(window: WindowId?, pane: StackedWindow)])
        -> [WindowId: Rect] {
        var here: [WindowId: Rect] = [:]
        for entry in identified { if let id = entry.window { here[id] = entry.pane.frame } }

        var pending = stale[monitor] ?? [:]
        for (id, frame) in pending where here[id] != frame { pending[id] = nil }
        // Recorded once: re-recording a window from a name the core hasn't withdrawn would suspend it
        // again where it now stands for good.
        for id in naming[monitor] ?? [] where pending[id] == nil {
            if let frame = here[id] { pending[id] = frame }
        }
        naming[monitor] = nil
        stale[monitor] = pending.isEmpty ? nil : pending
        return pending
    }

    /// Every re-cut is a `cut`: the veils are the ones already on the glass, and only the shapes under
    /// them move.
    private func watch(_ monitor: MonitorId) {
        settleGeneration[monitor, default: 0] &+= 1
        let mine = settleGeneration[monitor] ?? 0
        watches[monitor] = (0, Date().addingTimeInterval(Self.settleLimit))
        func again() {
            guard let watch = watches[monitor] else { return }
            // Settled, a window still standing where it was named stands there for good and declines
            // again.
            let settled = watch.quiet >= Self.settleQuiet || Date() >= watch.deadline
            if settled, stale[monitor] != nil {
                stale[monitor] = nil
                paint(monitor, change: .cut)
            }
            if watch.quiet >= Self.settleQuiet { steady[monitor] = painted[monitor] }
            guard !settled || isWriting() else {
                watches[monitor] = nil
                return
            }
            scheduler.schedule(after: Self.settleInterval) { [weak self] in
                guard let self, settleGeneration[monitor] == mine else { return }
                // Past the settle it is only a slow write being waited for, which yields to the frames.
                if !settled || !isPainting() {
                    let quiet = paint(monitor, change: .cut) ? 0 : (watches[monitor]?.quiet ?? 0) + 1
                    watches[monitor]?.quiet = quiet
                }
                again()
            }
        }
        again()
    }

    /// The only place the rule lives. Veils are bottom to top; `guessed` are the panes outlined without
    /// a corner read at rest. `stale` is where a moving pane was last read, `front` the desktop's
    /// frontmost window.
    static func veils(for bindings: [ScrimBinding],
                      over stacked: [(window: WindowId?, pane: StackedWindow)],
                      on display: Rect,
                      geometry: ScreenGeometry,
                      corner: @MainActor (WindowId?, CGWindowID) -> CornerReading? = { _, _ in nil },
                      stale: [WindowId: Rect] = [:],
                      front: CGWindowID? = nil)
        -> (veils: [ScrimVeil], drawn: [(WindowId, Double)], guessed: [CGWindowID]) {
        let wanted = Dictionary(bindings.map { ($0.window, $0.veil) }, uniquingKeysWith: { a, _ in a })
        let surface = geometry.cocoa(display)
        /// Outside a rounded corner is whatever the window stands on, so a square silhouette would veil
        /// a shadow or clear a corner of its neighbour.
        func silhouette(_ frame: Rect, _ radius: Double?) -> CGPath {
            let box = geometry.local(frame, in: surface)
            let corner = radius ?? fallbackCornerRadius
            guard corner > 0 else { return CGPath(rect: box, transform: nil) }
            return CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil)
        }

        // The frontmost window is never a sheet: a veiled window's sheet stands behind whatever took focus.
        // The desktop's front where the caller knows it, since focus may have gone to another screen.
        let front = front ?? stacked.first?.pane.number
        // Front to back, so "is anything behind me" is a question about the tail. A sheet is left out
        // rather than subtracted, so its window's veil carries it.
        let here = stacked.filter { $0.pane.frame.intersects(display) }
        let panes = here.enumerated().filter { index, entry in
            guard entry.window == nil, entry.pane.number != front,
                  let beneath = here[(index + 1)...].first(where: {
                      $0.pane.frame.intersects(entry.pane.frame)
                  })
            else { return true }
            let isSheet = beneath.window.flatMap { wanted[$0] } != nil
                && beneath.pane.frame.intersection(entry.pane.frame) == entry.pane.frame
            return !isSheet
        }.map { (id: $0.element.window, frame: $0.element.pane.frame, number: $0.element.pane.number) }

        let corners = panes.map { corner($0.id, $0.number) }
        let shapes = zip(panes, corners).map { silhouette($0.frame, $1?.radius) }

        /// A pane in front (a lower index) always comes out. Behind, only an opaque one the server has
        /// caught up with does: under a veiled one, the photograph lacks that window's own content, but
        /// declining there would be the larger error.
        func cuts(_ other: Int, from index: Int) -> Bool {
            guard panes[other].frame.intersects(panes[index].frame) else { return false }
            if other < index { return true }
            guard let id = panes[other].id else { return true }
            return wanted[id] == nil && stale[id] != panes[other].frame
        }

        var veils: [ScrimVeil] = []
        var drawn: [(WindowId, Double)] = []
        var outlined = IndexSet()
        for (index, pane) in panes.enumerated() {
            guard let id = pane.id, let veil = wanted[id] else { continue }
            var shape = shapes[index]
            outlined.insert(index)
            for other in panes.indices where other != index && cuts(other, from: index) {
                shape = shape.subtracting(shapes[other])
                outlined.insert(other)
            }
            veils.append(ScrimVeil(window: id, shape: shape, veil: veil))
            drawn.append((id, veil))
        }
        return (veils.reversed(), drawn,
                outlined.filter { corners[$0]?.isAtRest != true }.map { panes[$0].number })
    }
}
