import AppKit
import EmiraConfig
import EmiraCore
import EmiraMotion

@MainActor
public final class SettingsWindow: NSObject, NSWindowDelegate {

    private var scrims: [ScrimWindow] = []
    private var content: NSWindow?
    private var stage: Stage?
    private var clock: PreviewClock?

    private var draft: Draft
    private var take: Take
    private var motion = PreviewMotion()
    private var camera: CameraTravel
    private var projection: Projection

    /// Held still while a control is being dragged, so the loop never fights the hand.
    private var elapsed: Double = 0
    private var isDragging = false
    /// The file's text as of the change the banner is asking about, or `nil` when it is not up.
    private var pendingFile: String?
    private let environment = SettingsEnvironment()
    private var hoverGeneration = 0

    /// Write `rendered` only if the file still holds `basedOn`.
    private let onSave: @MainActor (_ rendered: String, _ basedOn: String) -> Void
    /// The composition is off the screen, and is sent exactly once.
    private let onClose: @MainActor () -> Void

    /// Held from `show()` to `close()`. AppKit owns a window that's ordered in, so a caller letting go of
    /// this buys no teardown, only a dim nobody answers.
    private var presented: SettingsWindow?
    /// A quadruple click on the dim is three `mouseDown`s past the threshold, so a second `close()` is
    /// ordinary.
    private var isClosing = false

    /// The window owns itself while it's up: the value returned is for talking to, and `dismiss()` ends
    /// it. An absent file is the caller's to turn into the starter document.
    @discardableResult
    public static func open(text: String,
                            onSave: @escaping @MainActor (_ rendered: String, _ basedOn: String) -> Void,
                            onClose: @escaping @MainActor () -> Void) throws -> SettingsWindow {
        let window = try SettingsWindow(text: text, onSave: onSave, onClose: onClose)
        window.show()
        return window
    }

    private init(text: String,
                 onSave: @escaping @MainActor (_ rendered: String, _ basedOn: String) -> Void,
                 onClose: @escaping @MainActor () -> Void) throws {
        self.draft = try Draft(text)
        self.onSave = onSave
        self.onClose = onClose
        let screen = Self.screenUnderPointer()
        let projection = Projection(screen: screen,
                                    mockWidth: Double(screen.frame.width)
                                        * SettingsStyle.mockWidthFraction)
        self.projection = projection
        self.camera = CameraTravel(projection.displayFrame)
        self.take = Catalog.take(for: .layout)
        super.init()
    }

    private static func screenUnderPointer() -> NSScreen {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(location) }
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    private func show() {
        let host = Self.screenUnderPointer()
        presented = self

        for screen in NSScreen.screens {
            let scrim = makeScrim(on: screen, interactive: screen == host)
            scrims.append(scrim)
            if screen == host { content = scrim }
        }

        buildContent(on: host)
        renderNow(settle: true)

        clock = PreviewClock(screen: host) { [weak self] dt in self?.advance(by: dt) }

        environment.onAppearance = { [weak self] in self?.restyle() }
        environment.onScreens = { [weak self] in self?.rebuildForScreens() }
        environment.onMotionPreference = { [weak self] in self?.renderNow(settle: true) }
        environment.start()

        stage?.move(to: .lifted)
        for scrim in scrims { scrim.orderFrontRegardless() }
        present(.seated, on: scrims)
        NSApp.activate()
        content?.makeKeyAndOrderFront(nil)
    }

    private func present(_ placement: Stage.Placement, on windows: [NSWindow],
                         then completion: @escaping @MainActor () -> Void = {}) {
        stage?.move(to: placement, over: animates ? SettingsStyle.present : 0)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = SettingsStyle.present
            context.timingFunction = SettingsStyle.presentCurve
            for window in windows { window.animator().alphaValue = placement.alpha }
        }, completionHandler: { MainActor.assumeIsolated(completion) })
    }

    private func makeScrim(on screen: NSScreen, interactive: Bool) -> ScrimWindow {
        let window = ScrimWindow(contentRect: screen.frame, styleMask: .borderless,
                                 backing: .buffered, defer: false)
        window.takesKey = interactive
        if interactive { window.onCancel = dismissal() }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = SettingsStyle.scrimLevel
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.animationBehavior = .none
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        window.setFrame(screen.frame, display: false)

        let backdrop = NSVisualEffectView(frame: CGRect(origin: .zero, size: screen.frame.size))
        backdrop.material = SettingsStyle.backdropMaterial
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.autoresizingMask = [.width, .height]

        // The dim takes the double click in `mouseDown`: a click recognizer on the effect view never
        // receives it.
        let dim = ScrimView(frame: backdrop.bounds)
        dim.wantsLayer = true
        dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(SettingsStyle.dim).cgColor
        dim.autoresizingMask = [.width, .height]
        dim.onDismiss = dismissal()
        backdrop.addSubview(dim)

        window.contentView = backdrop
        return window
    }

    /// Answers whether anyone was there: `false` means this object is gone with its scrims still up,
    /// and the views tear the scrims down themselves.
    private func dismissal() -> @MainActor () -> Bool {
        { [weak self] in
            guard let self else { return false }
            close()
            return true
        }
    }

    private func buildContent(on screen: NSScreen) {
        guard let backdrop = content?.contentView else { return }

        let desktop = DesktopView(projection: projection, backingScale: screen.backingScaleFactor)
        let slab = ControlSlab()
        slab.show(draft)
        slab.onChange = { [weak self] edit in self?.edit(edit) }
        slab.onDragChanged = { [weak self] dragging in self?.isDragging = dragging }
        slab.onSection = { [weak self] section in self?.sectionChanged(to: section) }
        slab.onHover = { [weak self] key in self?.hovered(key) }
        slab.onSave = { [weak self] in self?.commit() }
        slab.onDiscard = { [weak self] in self?.revert() }
        slab.onReload = { [weak self] in self?.acceptFile() }
        slab.onKeepEditing = { [weak self] in self?.dismissBanner() }

        let stage = Stage(desktop: desktop, slab: slab)
        let size = screen.frame.size
        stage.setFrameOrigin(CGPoint(x: ((size.width - stage.frame.width) / 2).rounded(),
                                     y: ((size.height - stage.frame.height) / 2).rounded()))

        backdrop.addSubview(stage)
        self.stage = stage
    }

    // Editing

    /// Without it, crossing the panel strobes the mock through every take on the way.
    static let hoverDwell: TimeInterval = 0.25

    private func sectionChanged(to section: Setting.Section) {
        play(Catalog.take(for: section))
    }

    private func hovered(_ key: String) {
        hoverGeneration &+= 1
        let mine = hoverGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDwell) { [weak self] in
            guard let self, hoverGeneration == mine,
                  let take = Catalog.take(for: key, config: draft.config) else { return }
            play(take)
        }
    }

    /// Restarts the take it edited: a new ladder plays from the top, not three rungs into a script that
    /// no longer exists.
    private func edit(_ edit: Draft.Edit) {
        draft.apply(edit)
        // Looked up after the edit lands, since the draft is an input to the catalog.
        if let take = Catalog.take(for: edit.key, config: draft.config) { play(take, restarting: true) }
        // Every control re-reads the draft, so a refused edit shows the file's value, not the typed one.
        stage?.slab.show(draft)
        renderNow(settle: false)
    }

    private func revert() {
        draft.discard()
        stage?.slab.show(draft)
        renderNow(settle: false)
    }

    private func commit() {
        onSave(draft.rendered, draft.baseline.rendered)
    }

    /// The watcher can't tell our own save from anyone else's write; the draft's baseline can.
    public func fileChanged(text: String) {
        guard text != draft.baseline.rendered else { return }
        pendingFile = text
        if draft.isDirty {
            stage?.slab.showBanner(true)
        } else {
            acceptFile()
        }
    }

    /// Take the file as it now stands, dropping whatever was unsaved.
    private func acceptFile() {
        guard let text = pendingFile else { return }
        pendingFile = nil
        stage?.slab.showBanner(false)
        try? draft.reload(text)
        stage?.slab.show(draft)
        renderNow(settle: false)
    }

    private func dismissBanner() {
        pendingFile = nil
        stage?.slab.showBanner(false)
    }

    /// A saved draft is its own baseline, so the write the watcher reports back is recognised as ours.
    public func saved() {
        draft.saved()
        stage?.slab.show(draft)
    }

    /// A retarget, not a cut, so every hover travels under the draft's springs. The same take again is
    /// left alone: restarting its loop would be a jump nobody asked for.
    private func play(_ take: Take, restarting: Bool = false) {
        guard take != self.take || restarting else { return }
        self.take = take
        elapsed = 0
        renderNow(settle: false)
    }

    private func renderNow(settle: Bool) {
        let state = PreviewModel.state(of: take, at: elapsed,
                                       config: draft.config, workingArea: projection.workingArea)
        if settle || !animates {
            motion.snap(to: state)
            camera.snap(to: framing(of: state))
        } else {
            motion.retarget(to: state, springs: PreviewSprings(draft.config),
                            landing: PreviewLanding(draft.config), head: state.head)
            camera.retarget(to: framing(of: state))
        }
        syncClock()
        // A snap is a teleport, not motion, so it isn't smeared. Under a running clock the tick draws, or
        // the panes would stand still for a frame.
        if settle || clock?.isRunning != true { draw(state, smeared: !settle) }
    }

    private func advance(by dt: Double) {
        if !isDragging && !take.isStatic { elapsed += dt }
        let state = PreviewModel.state(of: take, at: elapsed,
                                       config: draft.config, workingArea: projection.workingArea)

        // Retargeted every frame, before advancing, so a beat that fired since the last one travels
        // rather than cuts. With nothing moved, `retarget` touches no animator.
        if animates {
            // The window style and the cover govern every take, not only their own: they're what the
            // desktop will do once saved.
            motion.retarget(to: state, springs: PreviewSprings(draft.config),
                            landing: PreviewLanding(draft.config), head: state.head)
            camera.retarget(to: framing(of: state))
        } else {
            motion.snap(to: state)
            camera.snap(to: framing(of: state))
        }
        motion.advance(by: dt)
        motion.prune()
        camera.advance(by: dt)

        draw(state)
        syncClock()
    }

    /// Off the layout's frames, not the animated ones, so the lens and the desktop arrive together.
    private func framing(of state: PreviewState) -> Rect {
        state.camera.frame(of: state, in: projection)
    }

    private func draw(_ state: PreviewState, smeared: Bool = true) {
        stage?.desktop.render(scene: state.scene, frames: motion.frames(of: state),
                              targets: state.frames, camera: camera.current, scale: motion.scale,
                              pointer: state.pointer, cursor: state.scene.pointer,
                              showsPointer: state.isPointerShown,
                              fill: draft.config.fill,
                              motionBlur: smeared && animates ? draft.config.motionBlur : .off,
                              raised: state.raised,
                              showsFocus: state.showsFocus,
                              guides: motion.guides(of: state), mark: state.mark)
    }

    /// Reduce Motion drops the travel, not the demonstration: the beats still fire and the mock steps.
    private var animates: Bool { !SettingsEnvironment.prefersReducedMotion }

    private func restyle() {
        stage?.desktop.restyle()
        renderNow(settle: true)
    }

    /// Rebuilt wholesale rather than reconciled: the draft lives outside the views, so it costs a frame.
    private func rebuildForScreens() {
        guard !scrims.isEmpty else { return }
        for window in scrims { window.orderOut(nil) }
        scrims = []
        content = nil
        stage = nil
        clock?.invalidate()
        clock = nil
        motion = PreviewMotion()

        let host = Self.screenUnderPointer()
        projection = Projection(screen: host,
                                mockWidth: Double(host.frame.width) * SettingsStyle.mockWidthFraction)
        camera = CameraTravel(projection.displayFrame)
        for screen in NSScreen.screens {
            let scrim = makeScrim(on: screen, interactive: screen == host)
            scrims.append(scrim)
            if screen == host { content = scrim }
        }
        buildContent(on: host)
        renderNow(settle: true)
        clock = PreviewClock(screen: host) { [weak self] dt in self?.advance(by: dt) }
        for scrim in scrims {
            scrim.alphaValue = 1
            scrim.orderFrontRegardless()
        }
        content?.makeKeyAndOrderFront(nil)
    }

    private func syncClock() {
        if take.isStatic && motion.isSettled() && camera.isSettled() {
            clock?.stop()
        } else {
            clock?.start()
        }
    }

    // Coming down

    /// The only way to end one from outside: letting go of it doesn't.
    public func dismiss() {
        close()
    }

    private func close() {
        guard !isClosing else { return }
        isClosing = true
        environment.stop()
        clock?.invalidate()
        clock = nil
        let windows = scrims
        scrims = []
        content = nil
        // The stage stays: `windows` holds it until the lift is over.
        present(.lifted, on: windows) {
            for window in windows { window.orderOut(nil) }
        }
        onClose()
        // Last, since this object may not survive it.
        presented = nil
    }
}

@MainActor
final class ScrimView: NSView {
    var onDismiss: (@MainActor () -> Bool)?

    static let clicksToDismiss = 2

    /// Or the first click only activates the window, and dismissing takes three.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount >= Self.clicksToDismiss else { return }
        if onDismiss?() != true { ScrimWindow.tearDownOrphans() }
    }
}

/// Borderless answers `false` to `canBecomeKey` by default, and the symptom is a control that silently
/// ignores keystrokes.
@MainActor
final class ScrimWindow: NSWindow {
    var onCancel: (@MainActor () -> Bool)?
    var takesKey = false

    override var canBecomeKey: Bool { takesKey }
    override var canBecomeMain: Bool { takesKey }

    override func cancelOperation(_ sender: Any?) {
        if onCancel?() != true { Self.tearDownOrphans() }
    }

    /// Every scrim, not only the one pressed: a display left dimmed has nothing left to press.
    static func tearDownOrphans() {
        for window in NSApp.windows.compactMap({ $0 as? ScrimWindow }) { window.orderOut(nil) }
    }
}
