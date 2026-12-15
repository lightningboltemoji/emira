import AppKit
import EmiraCore

@MainActor
public protocol PeekPlane: AnyObject {
    func setPeeks(_ bindings: [PeekBinding], feedback: EventSink)
}

@MainActor
public final class NoPeeks: PeekPlane {
    public init() {}
    public func setPeeks(_ bindings: [PeekBinding], feedback: EventSink) {}
}

@MainActor
public protocol PeekSurface: AnyObject {
    var number: CGWindowID { get }
    /// `slice` is the part of `frame` its display shows.
    func place(slice: Rect, of frame: Rect)
    /// The first picture shows it.
    func setImage(_ image: CGImage)
    func retire()
}

public typealias PeekSurfaceFactory =
    @MainActor (_ window: WindowId, _ scale: CGFloat, _ geometry: ScreenGeometry,
                _ onClick: @escaping @MainActor (WindowId) -> Void) -> any PeekSurface

@MainActor
public final class PeekPanels: PeekPlane {

    private let filmer: any SurfaceFilmer
    private let still: @MainActor (WindowId, Size) -> CapturedSurface?
    private let build: PeekSurfaceFactory

    private var panels: [WindowId: any PeekSurface] = [:]
    private var standing: [WindowId: PeekBinding] = [:]
    private var pictured: [WindowId: Size] = [:]
    private var filmGeneration: [WindowId: Int] = [:]

    /// Re-applied when the displays change, which the core doesn't re-emit a set for.
    private var current: [PeekBinding] = []
    private var geometry: ScreenGeometry
    private var displays: [MonitorId: (frame: Rect, scale: CGFloat)] = [:]
    private var sink: EventSink?

    /// So the scrim cuts against what now stands on the glass.
    public var onChange: @MainActor () -> Void = {}

    public init(filmer: any SurfaceFilmer,
                still: @escaping @MainActor (WindowId, Size) -> CapturedSurface? = { _, _ in nil },
                geometry: ScreenGeometry = ScreenGeometry(flipHeight: 0),
                build: @escaping PeekSurfaceFactory = PeekPanel.init) {
        self.filmer = filmer
        self.still = still
        self.geometry = geometry
        self.build = build
    }

    public func setDisplays(geometry: ScreenGeometry,
                            displays: [(monitor: MonitorId, frame: Rect, scale: CGFloat)]) {
        self.geometry = geometry
        self.displays = Dictionary(displays.map { ($0.monitor, ($0.frame, $0.scale)) },
                                   uniquingKeysWith: { first, _ in first })
        retireEvery()
        apply(current)
    }

    public func setPeeks(_ bindings: [PeekBinding], feedback: EventSink) {
        sink = feedback
        current = bindings
        apply(bindings)
    }

    public func retireAll() {
        retireEvery()
        current = []
    }

    /// Lets the scrim veil a peek as the column it stands for.
    public func standIn(for number: CGWindowID) -> (window: WindowId, frame: Rect)? {
        guard let (id, _) = panels.first(where: { $0.value.number == number }),
              let binding = standing[id] else { return nil }
        return (id, binding.frame)
    }

    /// For an id that now names another window.
    public func forgetPicture(of id: WindowId) {
        pictured[id] = nil
        guard let binding = standing[id], let panel = panels[id] else { return }
        picture(binding, on: panel)
    }

    private func retireEvery() {
        for (id, panel) in panels {
            panel.retire()
            filmGeneration[id, default: 0] &+= 1
        }
        panels.removeAll()
        standing.removeAll()
        pictured.removeAll()
    }

    private func apply(_ bindings: [PeekBinding]) {
        let wanted = Set(bindings.map(\.window))
        for (id, panel) in panels where !wanted.contains(id) { take(id, panel) }
        for binding in bindings {
            let id = binding.window
            guard let display = displays[binding.monitor],
                  let slice = binding.frame.intersection(display.frame) else {
                if let panel = panels[id] { take(id, panel) }
                continue
            }
            let panel = panels[id] ?? build(id, display.scale, geometry) { [weak self] window in
                self?.sink?(.peekClicked(window))
            }
            panels[id] = panel
            let moved = standing[id].map { $0.frame != binding.frame } ?? false
            standing[id] = binding
            panel.place(slice: slice, of: binding.frame)
            if pictured[id] != binding.frame.size {
                picture(binding, on: panel)
            } else if moved, let kept = still(id, binding.frame.size) {
                // The cover that moved it filmed it on the way.
                panel.setImage(kept.image)
            }
        }
        onChange()
    }

    private func take(_ id: WindowId, _ panel: any PeekSurface) {
        panel.retire()
        panels[id] = nil
        standing[id] = nil
        pictured[id] = nil
        filmGeneration[id, default: 0] &+= 1
    }

    private func picture(_ binding: PeekBinding, on panel: any PeekSurface) {
        let id = binding.window
        pictured[id] = binding.frame.size
        if let kept = still(id, binding.frame.size) { panel.setImage(kept.image) }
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
            self.onChange()
        }
    }
}
