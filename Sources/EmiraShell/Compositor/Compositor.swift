import QuartzCore
import EmiraCore

@MainActor
public final class Compositor: CoverPlane {

    private var surfaces: [MonitorId: any CoverSurface]

    /// Layer ids are unique across displays, and one whose cover has come down misses.
    private var route: [LayerId: MonitorId] = [:]

    /// A departed display's raise is reported at once rather than wait on its overlay's display link,
    /// which would stall the transition until the hold deadline.
    public var isAttached: @MainActor (MonitorId) -> Bool = { _ in true }

    private var raiseGeneration: [MonitorId: Int] = [:]
    private var dismissGeneration: [MonitorId: Int] = [:]
    /// A presentation fence can fire more than once, and a second `coverOnScreen` would repeat the
    /// teleport.
    private var fenceOwed: Set<MonitorId> = []

    /// Raised and not yet being taken down. A surface keeps its layers through the dismissal's fade,
    /// but by then `drawn` should defer to the window server.
    private var drawing: Set<MonitorId> = []

    /// Kept so a rebuilt surface, flush with its display, is held clear again: the core still
    /// believes its pins are clear and re-emits nothing.
    private var clearing: [MonitorId: [PinnedFrame]] = [:]

    public init(surfaces: [(monitor: MonitorId, surface: any CoverSurface)]) {
        self.surfaces = Dictionary(surfaces.map { ($0.monitor, $0.surface) },
                                   uniquingKeysWith: { first, _ in first })
    }

    public convenience init(monitor: MonitorId, surface: any CoverSurface) {
        self.init(surfaces: [(monitor, surface)])
    }

    /// The core has closed every session by now (`State.setMonitors`), but a report can still be in
    /// flight, so a departed display's generations are bumped rather than dropped.
    public func setSurfaces(_ surfaces: [(monitor: MonitorId, surface: any CoverSurface)]) {
        self.surfaces = Dictionary(surfaces.map { ($0.monitor, $0.surface) },
                                   uniquingKeysWith: { first, _ in first })
        let live = Set(self.surfaces.keys)
        for (monitor, pins) in clearing where live.contains(monitor) {
            self.surfaces[monitor]?.setClearing(pins)
        }
        clearing = clearing.filter { live.contains($0.key) }
        route = route.filter { live.contains($0.value) }
        drawing = drawing.filter(live.contains)
        fenceOwed = fenceOwed.filter(live.contains)
        for monitor in raiseGeneration.keys where !live.contains(monitor) {
            raiseGeneration[monitor]? &+= 1
        }
        for monitor in dismissGeneration.keys where !live.contains(monitor) {
            dismissGeneration[monitor]? &+= 1
        }
    }

    public func beginFrame() {
        CATransaction.begin()
        // The core computes every frame's position; without this each blit starts an implicit 0.25 s
        // animation between them.
        CATransaction.setDisableActions(true)
    }

    public func endFrame() {
        CATransaction.commit()
    }

    public func raiseCover(on monitor: MonitorId, _ bindings: [LayerBinding],
                           onScreen: @escaping @MainActor () -> Void) {
        let mine = (raiseGeneration[monitor] ?? 0) &+ 1
        raiseGeneration[monitor] = mine
        route = route.filter { $0.value != monitor }
        bind(bindings, to: monitor)
        drawing.insert(monitor)
        guard let surface = surfaces[monitor], isAttached(monitor) else {
            fenceOwed.remove(monitor)
            return onScreen()
        }
        fenceOwed.insert(monitor)
        surface.raiseCover(bindings) { [weak self] in
            guard let self, self.raiseGeneration[monitor] == mine,
                  self.fenceOwed.remove(monitor) != nil else { return }
            onScreen()
        }
    }

    public func extendCover(on monitor: MonitorId, _ bindings: [LayerBinding]) {
        bind(bindings, to: monitor)
        surfaces[monitor]?.extendCover(bindings)
    }

    public func setClearing(on monitor: MonitorId, _ pins: [PinnedFrame]) {
        clearing[monitor] = pins.isEmpty ? nil : pins
        surfaces[monitor]?.setClearing(pins)
    }

    public func setLayerFrame(_ layer: LayerId, to rect: Rect) {
        surface(of: layer)?.setLayerFrame(layer, to: rect)
    }

    public func setLayerOpacity(_ layer: LayerId, to opacity: Double) {
        surface(of: layer)?.setLayerOpacity(layer, to: opacity)
    }

    public func setScale(on monitor: MonitorId, _ scale: Double) {
        surfaces[monitor]?.setScale(scale)
    }

    public func hideLayer(_ layer: LayerId) {
        surface(of: layer)?.hideLayer(layer)
    }

    public func refreshLayer(_ layer: LayerId) {
        surface(of: layer)?.refreshLayer(layer)
    }

    /// Every surface, not a routed one: a veil set names windows, and a window is drawn by whichever
    /// covers show it.
    public func refreshVeils() {
        for surface in surfaces.values { surface.refreshVeils() }
    }

    public func elevate(_ layer: LayerId) {
        surface(of: layer)?.elevate(layer)
    }

    public func dismiss(on monitor: MonitorId, over duration: TimeInterval,
                        completion: @escaping @MainActor () -> Void) {
        let mine = (dismissGeneration[monitor] ?? 0) &+ 1
        dismissGeneration[monitor] = mine
        route = route.filter { $0.value != monitor }
        drawing.remove(monitor)
        guard let surface = surfaces[monitor] else { return completion() }
        surface.dismiss(over: duration) { [weak self] in
            guard let self, self.dismissGeneration[monitor] == mine else { return }
            completion()
        }
    }

    public var drawn: [DrawnWindow] {
        surfaces.filter { drawing.contains($0.key) }.sorted { $0.key < $1.key }.flatMap { $0.value.drawn }
    }

    private func bind(_ bindings: [LayerBinding], to monitor: MonitorId) {
        for binding in bindings { route[binding.layer] = monitor }
    }

    private func surface(of layer: LayerId) -> (any CoverSurface)? {
        route[layer].flatMap { surfaces[$0] }
    }
}
