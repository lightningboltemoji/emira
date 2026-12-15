import AppKit
import EmiraCore

@MainActor
public protocol HoistPlane: AnyObject {
    /// Bottom to top.
    func setHoists(_ bindings: [HoistBinding], feedback: EventSink)
}

@MainActor
public protocol HoistSurface: AnyObject {
    var frame: Rect { get }
    var isRevealed: Bool { get }
    /// `0` is the front of the level.
    var handle: Int { get }

    func place(at frame: Rect)
    /// Pays a reveal that was owed, and cross-fades over a picture already showing.
    func setImage(_ image: CGImage)
    /// Shows it and takes clicks, or owes that until a picture arrives.
    func reveal()
    /// Stops taking clicks; the picture stays until `conceal`.
    func release()
    /// The surface and its picture stay.
    func conceal(over duration: TimeInterval, completion: @escaping @MainActor () -> Void)
    func order(above handle: Int)
    func retire()
}

public typealias HoistSurfaceFactory =
    @MainActor (_ window: WindowId, _ frame: Rect, _ scale: CGFloat, _ geometry: ScreenGeometry,
                _ onClick: @escaping @MainActor (WindowId) -> Void) -> any HoistSurface

@MainActor
public final class HoistPanels: HoistPlane {

    private let filmer: any SurfaceFilmer
    private let probe: any StackProbe
    private let scheduler: any DelayScheduler
    private let build: HoistSurfaceFactory
    private var panels: [WindowId: any HoistSurface] = [:]
    /// Written when a film is asked for, so a set arriving mid-flight doesn't order a second. Size
    /// alone, since a window that moved still shows the pixels it was filmed with.
    private var pictured: [WindowId: Size] = [:]
    private var filmGeneration: [WindowId: Int] = [:]
    private var fenceGeneration: [WindowId: Int] = [:]

    /// Re-applied when the displays change, which the core doesn't re-emit a set for.
    private var current: [HoistBinding] = []

    private var geometry: ScreenGeometry
    private var scales: [MonitorId: CGFloat] = [:]

    private var sink: EventSink?

    /// A second look waits for it: a burial is usually also a cover, whose capture head is the latency
    /// anyone feels.
    public var isIdle: @MainActor () -> Bool = { true }
    private var lookingAgain: Set<WindowId> = []
    private var filmedAt: [WindowId: Date] = [:]

    /// A reading of the window server then waits on our own frames.
    public var isPainting: @MainActor () -> Bool = { false }
    /// While a focus emira asked for may still be on its way to the glass, a reading of the window
    /// server would correct the core backwards.
    public var isFocusSettling: @MainActor () -> Bool = { false }
    private var setGeneration = 0
    /// `DelayScheduler` cancels nothing, so a ticket owns the audit that's due.
    private var auditDue: Date?
    private var auditTicket = 0
    /// So a reading the core couldn't act on is reported once.
    private var reported: [WindowId: [WindowId]] = [:]

    public init(filmer: any SurfaceFilmer, probe: any StackProbe, scheduler: any DelayScheduler,
                geometry: ScreenGeometry = ScreenGeometry(flipHeight: 0),
                grace: TimeInterval = HoistPanels.releaseGrace,
                refresh: TimeInterval = HoistPanels.refreshInterval,
                build: @escaping HoistSurfaceFactory = HoistPanel.init) {
        self.filmer = filmer
        self.probe = probe
        self.scheduler = scheduler
        self.geometry = geometry
        self.grace = grace
        self.refresh = refresh
        self.build = build
    }

    /// Generous: overshooting costs a stale title bar, undershooting the flash.
    public static let releaseGrace: TimeInterval = 0.5
    private let grace: TimeInterval

    /// Only keeps a server that answers at once from turning the fence into a spin.
    private static let releaseInterval: TimeInterval = 1.0 / 120

    public func setDisplays(geometry: ScreenGeometry, scales: [MonitorId: CGFloat]) {
        self.geometry = geometry
        self.scales = scales
        retireEvery()
        // The layers holding the pictures went with the panels.
        pictured.removeAll()
        apply(current)
    }

    public func setHoists(_ bindings: [HoistBinding], feedback: EventSink) {
        sink = feedback
        current = bindings
        setGeneration &+= 1
        reported.removeAll()
        apply(bindings)
        if !bindings.isEmpty { scheduleAudit(after: Self.auditInterval) }
    }

    public func retireAll() {
        retireEvery()
        pictured.removeAll()
        current = []
    }

    private func retireEvery() {
        for (id, panel) in panels.merging(retiring, uniquingKeysWith: { held, _ in held }) {
            panel.retire()
            fenceGeneration[id, default: 0] &+= 1
            filmGeneration[id, default: 0] &+= 1
        }
        panels.removeAll()
        retiring.removeAll()
    }

    private func apply(_ bindings: [HoistBinding]) {
        let wanted = Set(bindings.map(\.window))
        for (id, panel) in panels where !wanted.contains(id) {
            // State first: a probe may answer at once.
            panels[id] = nil
            filmGeneration[id, default: 0] &+= 1
            retiring[id] = panel
            panel.release()
            fence(id, panel) { [weak self] in
                panel.retire()
                self?.retiring[id] = nil
                self?.pictured[id] = nil
                self?.filmedAt[id] = nil
            }
        }

        var below: (any HoistSurface)?
        for binding in bindings {
            guard let panel = panel(for: binding) else { continue }
            panel.place(at: binding.frame)
            panel.order(above: below?.handle ?? 0)
            below = panel
            if pictured[binding.window] != binding.frame.size { film(binding) }
            switch binding.state {
            case .covered:
                fenceGeneration[binding.window, default: 0] &+= 1
                if !panel.isRevealed {
                    lookAgain(at: binding.window, after: Self.burialSettle)
                    scheduleAudit(after: Self.burialSettle)
                }
                panel.reveal()
            case .standby:
                guard panel.isRevealed else { continue }
                panel.release()
                fence(binding.window, panel) { panel.conceal(over: HoistPanel.concealDuration) {} }
            }
        }
    }

    /// Dropped by the core and still fading.
    private var retiring: [WindowId: any HoistSurface] = [:]

    private func panel(for binding: HoistBinding) -> (any HoistSurface)? {
        if let existing = panels[binding.window] { return existing }
        if let returning = retiring.removeValue(forKey: binding.window) {
            fenceGeneration[binding.window, default: 0] &+= 1
            panels[binding.window] = returning
            return returning
        }
        guard let scale = scales[binding.monitor] else { return nil }
        let made = build(binding.window, binding.frame, scale, geometry) { [weak self] id in
            self?.sink?(.hoistClicked(id))
        }
        panels[binding.window] = made
        lookAgain(at: binding.window, after: Self.openingSettle)
        return made
    }

    /// Long enough for the app to have drawn the float without focus.
    static let burialSettle: TimeInterval = 0.3
    /// An app can put a window up before it has drawn anything into it.
    static let openingSettle: TimeInterval = 1.0
    static let idleRetry: TimeInterval = 0.25
    public static let refreshInterval: TimeInterval = 2.0
    private let refresh: TimeInterval

    /// For an id that now names another window.
    public func forgetPicture(of id: WindowId) {
        pictured[id] = nil
        if panels[id] != nil { lookAgain(at: id, after: 0) }
    }

    /// When a cover comes down, pictures showing are filmed again, paced, rather than kept live: an
    /// `SCStream` would hold the screen-recording indicator lit while a float is buried.
    public func desktopSettled() {
        if !current.isEmpty { scheduleAudit(after: 0) }
        let now = Date()
        for (id, panel) in panels where panel.isRevealed
            && now.timeIntervalSince(filmedAt[id] ?? .distantPast) >= refresh {
            lookAgain(at: id, after: 0)
        }
    }

    static let auditInterval: TimeInterval = 1.5
    static let auditRetry: TimeInterval = 0.25

    public func mayHaveRestacked() {
        if !current.isEmpty { scheduleAudit(after: Self.restackSettle) }
    }

    /// A click restacks on the press, so this is margin; a reading taken too early agrees with the set
    /// and reports nothing.
    static let restackSettle: TimeInterval = 0.1

    private func scheduleAudit(after delay: TimeInterval) {
        let due = Date().addingTimeInterval(delay)
        if let auditDue, auditDue <= due { return }
        auditDue = due
        auditTicket &+= 1
        let mine = auditTicket
        scheduler.schedule(after: delay) { [weak self] in
            guard let self, auditTicket == mine else { return }
            auditDue = nil
            audit()
            if !current.isEmpty { scheduleAudit(after: Self.auditInterval) }
        }
    }

    private func audit() {
        guard !current.isEmpty else { return }
        guard !isPainting(), !isFocusSettling() else { return scheduleAudit(after: Self.auditRetry) }
        let asked = setGeneration
        let states = Dictionary(current.map { ($0.window, $0.state) }, uniquingKeysWith: { first, _ in first })
        probe.windowsOver(Set(states.keys)) { [weak self] reading in
            guard let self, let reading, setGeneration == asked, !isFocusSettling() else { return }
            for (id, over) in reading.sorted(by: { $0.key < $1.key }) {
                guard let state = states[id], (state == .covered) == over.isEmpty,
                      reported[id] != over else { continue }
                reported[id] = over
                sink?(.stackRead(id, over: over))
            }
        }
    }

    private func lookAgain(at id: WindowId, after delay: TimeInterval) {
        guard lookingAgain.insert(id).inserted else { return }
        scheduler.schedule(after: delay) { [weak self] in self?.filmWhenIdle(id) }
    }

    private func filmWhenIdle(_ id: WindowId) {
        guard panels[id] != nil, let binding = current.first(where: { $0.window == id }) else {
            lookingAgain.remove(id)
            return
        }
        guard isIdle() else {
            scheduler.schedule(after: Self.idleRetry) { [weak self] in self?.filmWhenIdle(id) }
            return
        }
        lookingAgain.remove(id)
        film(binding)
    }

    /// Polled, since nothing announces a raise reaching the glass. After `grace` it runs `then` anyway:
    /// a fence is a delay, not a veto, or the shell would keep a picture the core had dropped.
    private func fence(_ id: WindowId, _ panel: any HoistSurface,
                       then: @escaping @MainActor () -> Void) {
        fenceGeneration[id, default: 0] &+= 1
        ask(id, panel, until: Date().addingTimeInterval(grace),
            generation: fenceGeneration[id] ?? 0, then: then)
    }

    private func ask(_ id: WindowId, _ panel: any HoistSurface, until deadline: Date,
                     generation mine: Int, then: @escaping @MainActor () -> Void) {
        probe.isCovered(id, within: panel.frame, orBy: []) { [weak self] covered in
            guard let self, self.fenceGeneration[id] == mine else { return }
            guard covered, Date() < deadline else { return then() }
            self.scheduler.schedule(after: Self.releaseInterval) { [weak self] in
                guard let self, self.fenceGeneration[id] == mine else { return }
                self.ask(id, panel, until: deadline, generation: mine, then: then)
            }
        }
    }

    private func film(_ binding: HoistBinding) {
        let id = binding.window
        pictured[id] = binding.frame.size
        filmedAt[id] = Date()
        filmGeneration[id, default: 0] &+= 1
        let mine = filmGeneration[id] ?? 0
        filmer.film(id, on: binding.monitor) { [weak self] surface in
            guard let self, self.filmGeneration[id] == mine else { return }
            guard let surface else {
                // Forgotten, so the next set asks again.
                self.pictured[id] = nil
                return
            }
            self.panels[id]?.setImage(surface.image)
        }
    }
}
