import AppKit
import CoreGraphics
import EmiraCore
import EmiraGuide

@MainActor
public protocol GuideSurface: AnyObject {
    var backingScale: CGFloat { get }
    func isShown(_ renderer: any GuideRenderer) -> Bool
    func adopt(_ renderer: any GuideRenderer)
    func place(_ renderer: any GuideRenderer, at panel: Rect)
    func show(_ renderer: any GuideRenderer)
    /// Idempotent; a zero `duration` is a cut.
    func hide(_ renderer: any GuideRenderer, over duration: TimeInterval)
}

@MainActor
public final class Guide {

    private let panel: any GuideSurface
    private let monitor: MonitorId
    private let renderers: [any GuideRenderer]
    private let scheduler: any DelayScheduler
    private let sources: GuideSources

    private var trigger: GuideTrigger?
    /// Bumped by every re-arm: `DelayScheduler` can't cancel, so a dwell no longer current does nothing.
    /// Per style, since each leaves after its own table's `duration`.
    private var dwells: [GuideStyle: Int] = [:]

    public init(panel: any GuideSurface, monitor: MonitorId, icons: GuideIcons, names: GuideNames,
                scheduler: any DelayScheduler,
                still: @escaping @MainActor (WindowId) -> CGImage? = { _ in nil }) {
        self.panel = panel
        self.monitor = monitor
        self.scheduler = scheduler
        self.sources = GuideSources(still: still, icon: { [icons] in icons.icon(for: $0) },
                                    name: { [names] in names.name(for: $0) })
        self.renderers = GuideStyle.renderers(contentsScale: panel.backingScale)
        for renderer in renderers { panel.adopt(renderer) }
    }

    /// Seeds the trigger without showing anything, so the first reaction is to what happens next.
    public func prime(_ state: State) {
        trigger = GuideTrigger(state: state, monitor: monitor)
    }

    public func stateChanged(_ state: State) {
        let settings = state.config.guide
        let live = settings.enabledStyles
        for renderer in renderers where !live.contains(renderer.style) { lower(renderer, over: 0) }
        guard !live.isEmpty else { return retire() }
        guard let input = GuideInput(state: state, monitor: monitor) else { return }

        let next = GuideTrigger(state: state, monitor: monitor)
        let moved = next != trigger
        trigger = next

        let palette = GuidePalette.system
        for renderer in renderers where live.contains(renderer.style) {
            guard moved || panel.isShown(renderer) else { continue }
            guard let drawing = GuideDrawing.of(renderer.style, input: input, settings: settings,
                                                face: GuideTypeface.face,
                                                name: sources.name) else {
                lower(renderer, over: 0)
                continue
            }
            renderer.draw(drawing, settings: settings, scale: 1, palette: palette, sources: sources)
            panel.place(renderer, at: drawing.panel)
            panel.show(renderer)

            // So a dwell runs from when everything stops, not from the key press.
            if moved || state.motion.needsFrames {
                arm(renderer, after: settings.table(of: renderer.style).duration)
            }
        }
    }

    private func retire() {
        trigger = nil
        for renderer in renderers { lower(renderer, over: 0) }
    }

    private func lower(_ renderer: any GuideRenderer, over duration: TimeInterval) {
        dwells[renderer.style, default: 0] &+= 1
        panel.hide(renderer, over: duration)
    }

    private func arm(_ renderer: any GuideRenderer, after seconds: TimeInterval) {
        let style = renderer.style
        dwells[style, default: 0] &+= 1
        let mine = dwells[style]
        scheduler.schedule(after: seconds) { [weak self] in
            guard let self, self.dwells[style] == mine else { return }
            self.panel.hide(renderer, over: GuideFade.down)
        }
    }
}
