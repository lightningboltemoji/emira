import AppKit
import QuartzCore
import EmiraCore
import EmiraGuide
import EmiraMotion

@MainActor
final class DesktopView: NSView {

    private let monitor = CALayer()
    /// The display's rounded edge, and the clip the camera moves inside.
    private let ground = CALayer()
    private let paper = CALayer()
    /// The cover's strip: the tiled panes, clipped to the display and scaled about its centre, as a
    /// pinch scales the cover. A float is no part of the strip, so it stays outside, unscaled.
    private let strip = CALayer()
    private let menuBar: MockMenuBar
    private let pointer = CAShapeLayer()
    private var guides: [GuideStyle: any GuideRenderer]
    private let mark = CALayer()
    /// Cached: a sample per frame would be a crop and a downscale to move a lens.
    private var sampledInk: (over: CGRect, ink: CGColor)?
    private let cue: CueLayer
    private var panes: [WindowId: PaneLayer] = [:]

    private var projection: Projection
    /// `projection` looking wherever the camera has got to this frame; everything inside the clip is
    /// placed with it.
    private var framing: Projection
    private var placedBand: CGSize = .zero
    /// Where each fade is already headed, so it starts once rather than every frame.
    private var pointerShown: Float?
    private var cueShown: Float?
    /// Per guide, since two can be fading out at once.
    private var guideOpacity: [GuideStyle: Float] = [:]
    private var backingScale: CGFloat
    private var wallpaper = Wallpaper(image: nil, gravity: .resizeAspectFill, fill: .windowBackgroundColor)

    init(projection: Projection, backingScale: CGFloat) {
        self.projection = projection
        self.framing = projection
        self.backingScale = backingScale
        self.menuBar = MockMenuBar(scale: backingScale)
        self.cue = CueLayer(scale: backingScale)
        self.guides = Self.renderers(contentsScale: backingScale)
        super.init(frame: CGRect(origin: .zero, size: projection.mockSize))
        wantsLayer = true
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// A click on the mock stops here: `nil` would let it fall through to the scrim, which dismisses.
    override func hitTest(_ point: NSPoint) -> NSView? {
        // In this view's superview's coordinates, which is what `hitTest` is handed.
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {}

    /// So a first click into an inactive window is swallowed here too.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func build() {
        guard let host = layer else { return }
        host.contentsScale = backingScale

        monitor.frame = CGRect(origin: .zero, size: projection.mockSize)
        monitor.contentsScale = backingScale
        monitor.cornerRadius = SettingsStyle.monitorRadius
        monitor.cornerCurve = .continuous
        monitor.backgroundColor = NSColor.black.cgColor
        monitor.borderWidth = SettingsStyle.monitorEdgeWidth
        monitor.borderColor = SettingsStyle.monitorEdge
        monitor.shadowColor = NSColor.black.cgColor
        monitor.shadowOpacity = SettingsStyle.monitorShadowOpacity
        monitor.shadowRadius = SettingsStyle.monitorShadowRadius
        monitor.shadowOffset = SettingsStyle.monitorShadowOffset
        host.addSublayer(monitor)

        ground.frame = CGRect(origin: .zero, size: projection.mockSize)
        ground.contentsScale = backingScale
        ground.cornerRadius = SettingsStyle.monitorRadius
        ground.cornerCurve = .continuous
        ground.masksToBounds = true
        monitor.addSublayer(ground)

        paper.contentsScale = backingScale
        paper.contentsGravity = .resizeAspectFill
        paper.zPosition = -10
        ground.addSublayer(paper)

        ground.addSublayer(menuBar.layer)

        strip.masksToBounds = true
        ground.addSublayer(strip)

        // By rank, not insertion order: panes are added as their windows appear, so anything added now
        // would end up under them.
        mark.zPosition = 5
        pointer.zPosition = 20

        mark.isHidden = true
        ground.addSublayer(mark)
        ground.addSublayer(cue.layer)
        adoptGuides()

        pointer.contentsScale = backingScale
        pointer.fillColor = NSColor.white.cgColor
        pointer.strokeColor = NSColor.black.withAlphaComponent(0.55).cgColor
        pointer.lineWidth = 0.75
        pointer.lineJoin = .round
        pointer.isHidden = true
        pointer.shadowColor = NSColor.black.cgColor
        pointer.shadowOpacity = 0.4
        pointer.shadowRadius = 2
        pointer.shadowOffset = CGSize(width: 0, height: -1)
        ground.addSublayer(pointer)

        loadWallpaper()
        layoutChrome()
    }

    var mockSize: CGSize { projection.mockSize }

    /// Panes are dropped rather than repainted: the pool rebuilds them on the next frame, so nothing
    /// re-lists their colours.
    func restyle() {
        monitor.borderColor = SettingsStyle.monitorEdge
        mark.backgroundColor = SettingsStyle.markInk
        cue.reproject(scale: backingScale)
        cueShown = nil
        // The guide takes its colours as an argument every frame, so the next one restyles it.
        for pane in panes.values { pane.layer.removeFromSuperlayer() }
        panes.removeAll()
        placedBand = .zero
        loadWallpaper()
        layoutChrome()
    }

    func reproject(_ projection: Projection, backingScale: CGFloat) {
        self.projection = projection
        self.framing = projection
        self.backingScale = backingScale
        frame = CGRect(origin: frame.origin, size: projection.mockSize)
        monitor.frame = CGRect(origin: .zero, size: projection.mockSize)
        ground.frame = monitor.frame
        menuBar.reproject(scale: backingScale)
        cue.reproject(scale: backingScale)
        cueShown = nil
        // Pooled layers carry the old display's `contentsScale`, so panes and guides are rebuilt rather
        // than adjusted.
        for pane in panes.values { pane.layer.removeFromSuperlayer() }
        panes.removeAll()
        for renderer in guides.values { renderer.layer.removeFromSuperlayer() }
        guides = Self.renderers(contentsScale: backingScale)
        adoptGuides()
        for layer in [monitor, ground, paper, strip, mark, pointer as CALayer] {
            layer.contentsScale = backingScale
        }
        placedBand = .zero
        loadWallpaper()
        layoutChrome()
    }

    /// The bar's contents are re-measured only when the band changes shape, not on every frame of a pan.
    private func layoutChrome() {
        paper.frame = framing.mock(projection.displayFrame)
        // Bounds and position rather than a frame, which a scaled layer can't take.
        strip.bounds = CGRect(origin: .zero, size: paper.frame.size)
        strip.position = CGPoint(x: paper.frame.midX, y: paper.frame.midY)

        let band = CGFloat(framing.menuBandHeight)
        let width = paper.frame.width
        let size = CGSize(width: width, height: band)
        if size != placedBand {
            placedBand = size
            menuBar.place(width: width, height: band, projection: framing,
                          luminance: wallpaper.luminanceUnderMenuBar(layer: projection.mockSize,
                                                                     band: CGFloat(projection.menuBandHeight)))
        }
        // Against the wallpaper rather than the clip, so the bar slides with the display under a camera.
        menuBar.layer.frame = CGRect(x: paper.frame.minX, y: paper.frame.maxY - band,
                                     width: width, height: band)
    }

    private func loadWallpaper() {
        let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        wallpaper = Wallpaper.current(for: screen)
        paper.contents = wallpaper.image
        paper.contentsGravity = wallpaper.gravity
        paper.minificationFilter = .trilinear
        paper.backgroundColor = wallpaper.fill.cgColor
        ground.backgroundColor = wallpaper.fill.cgColor
        sampledInk = nil
    }

    // A frame

    /// `targets` are where the layout puts each window, with nothing in flight: what says a pane has
    /// arrived and its still can be retaken.
    func render(scene: Scene, frames: [WindowId: Rect], targets: [WindowId: Rect],
                camera: Rect, scale: Double = 1, pointer location: Point? = nil,
                cursor: MockPointer? = nil, showsPointer: Bool = true,
                animation: WindowAnimation = .stretch, motionBlur: MotionBlur = .off,
                raised: WindowId? = nil, showsFocus: Bool = true,
                guides: [GuideFrame] = [], mark drawn: Mark.Drawn? = nil) {
        CATransaction.begin()
        // The animators drive every frame; an implicit animation would fight them.
        CATransaction.setDisableActions(true)

        framing = projection.looking(at: camera)
        layoutChrome()
        strip.transform = CATransform3DMakeScale(scale, scale, 1)

        reconcile(scene)
        for window in scene.windows {
            guard let frame = frames[window.id], let pane = panes[window.id] else { continue }
            capture(pane, drawn: frame.size, target: targets[window.id]?.size)
            let mock = framing.mock(frame)
            let local = scene.isFloat(window.id)
                ? mock : mock.offsetBy(dx: -paper.frame.minX, dy: -paper.frame.minY)
            pane.place(local,
                       focused: showsFocus && window.id == scene.focus, projection: framing,
                       animation: animation, blur: motionBlur)
            // A dragged edge grows across a neighbour that hasn't moved, so its window is raised.
            pane.layer.zPosition = window.id == raised ? 2 : (scene.isFloat(window.id) ? 1 : 0)
        }
        place(cue: scene.cue)
        place(mark: drawn)
        place(guides: guides)
        place(pointer: location, cursor: cursor, shown: showsPointer)

        CATransaction.commit()
    }

    /// The gutter is a region of the screen and grows with the camera; the tick is an annotation and
    /// stays a point wide however far in the lens is.
    private func place(mark drawn: Mark.Drawn?) {
        guard let drawn else { return mark.isHidden = true }
        mark.isHidden = false
        let rect = framing.mock(drawn.rect)
        let thick = CGRect(x: rect.minX, y: rect.minY,
                           width: max(rect.width, Self.markThickness),
                           height: max(rect.height, Self.markThickness))
        switch drawn {
        case .flush:
            mark.backgroundColor = SettingsStyle.markInk
            mark.borderWidth = 0
        case .gutter:
            // The accent outline says which edge; the wash, inked against the wallpaper, says how much.
            // At `0` the border fills a point-thick rect, with no special case.
            mark.backgroundColor = gutterInk(over: thick)
            mark.borderColor = SettingsStyle.markInk
            mark.borderWidth = Self.markThickness
        }
        // Slid inside the monitor's border, which would otherwise paint over a mark at the display's
        // edge.
        let inside = ground.bounds.insetBy(dx: SettingsStyle.monitorEdgeWidth,
                                           dy: SettingsStyle.monitorEdgeWidth)
        mark.frame = CGRect(
            x: min(max(thick.minX, inside.minX), max(inside.maxX - thick.width, inside.minX)),
            y: min(max(thick.minY, inside.minY), max(inside.maxY - thick.height, inside.minY)),
            width: thick.width, height: thick.height)
    }

    private static let markThickness: CGFloat = 1

    /// Sampled through the wallpaper layer rather than the slab: under a push-in the picture is bigger
    /// than the clip and slid sideways.
    private func gutterInk(over band: CGRect) -> CGColor {
        if let sampled = sampledInk, sampled.over == band { return sampled.ink }
        let depth = SettingsStyle.inkSampleDepth
        let wide = band.insetBy(dx: band.width < depth ? -(depth - band.width) / 2 : 0,
                                dy: band.height < depth ? -(depth - band.height) / 2 : 0)
        // The picture's own space, origin at its top left — where `Wallpaper` measures.
        let region = CGRect(x: wide.minX - paper.frame.minX, y: paper.frame.maxY - wide.maxY,
                            width: wide.width, height: wide.height)
        let ink = wallpaper.luminance(of: region, layer: paper.frame.size) > SettingsStyle.inkFlip
            ? SettingsStyle.gutterOverLight : SettingsStyle.gutterOverDark
        sampledInk = (band, ink)
        return ink
    }

    /// Against the slab rather than the camera: it belongs to the window, so a push-in leaves it put.
    private func place(cue badge: Cue?) {
        cue.place(badge, in: projection.mockSize)
        let opacity: Float = switch badge?.answer {
        case nil: 0
        case .taken: 1
        case .declined: SettingsStyle.cueDeclinedOpacity
        }
        fade(cue.layer, to: opacity, from: &cueShown)
    }

    /// Explicit, since frames are drawn with implicit animations off. `was` is what's already on screen:
    /// re-adding the animation every frame would restart it every frame.
    private func fade(_ layer: CALayer, to opacity: Float, from was: inout Float?,
                      rising: CFTimeInterval = SettingsStyle.fadeIn,
                      falling: CFTimeInterval = SettingsStyle.fadeOut) {
        guard was != opacity else { return }
        let from = was ?? opacity
        was = opacity
        layer.opacity = opacity
        guard from != opacity else { return }
        let rises = opacity > from
        let duration = rises ? rising : falling
        // A zero duration is a cut asked for, which is what a guide's arrival is.
        guard duration > 0 else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: rises ? .easeOut : .easeIn)
        layer.add(fade, forKey: "fade")
    }

    private func capture(_ pane: PaneLayer, drawn: Size, target: Size?) {
        guard let target else { return }
        guard pane.capturedSize != nil else { return pane.capture(size: target, projection: projection) }
        let arrived = abs(drawn.width - target.width) < Self.arrivalEpsilon
            && abs(drawn.height - target.height) < Self.arrivalEpsilon
        if arrived { pane.capture(size: target, projection: projection) }
    }

    /// `PreviewMotion`'s settle epsilon, so a pruned animator and a retaken still are one moment.
    private static let arrivalEpsilon: Double = 0.5

    private func place(guides frames: [GuideFrame]) {
        // A guide on its way out keeps the panel and the picture it left with.
        let live = Set(frames.map(\.style))
        for (style, renderer) in guides {
            var shown = guideOpacity[style]
            fade(renderer.layer, to: live.contains(style) ? 1 : 0, from: &shown,
                 rising: GuideFade.up, falling: GuideFade.down)
            guideOpacity[style] = shown
        }
        for frame in frames {
            guard let renderer = guides[frame.style] else { continue }
            renderer.draw(frame.drawing, settings: frame.settings, scale: framing.scale,
                          palette: SettingsStyle.guidePalette, sources: mockSources)
            renderer.layer.frame = framing.mock(frame.panel)
        }
    }

    func guideLayer(_ style: GuideStyle) -> CALayer? { guides[style]?.layer }

    private static func renderers(contentsScale: CGFloat) -> [GuideStyle: any GuideRenderer] {
        GuideStyle.renderers(contentsScale: contentsScale)
            .reduce(into: [:]) { set, renderer in set[renderer.style] = renderer }
    }

    private func adoptGuides() {
        guideOpacity = [:]
        for (index, style) in GuideStyle.allCases.enumerated() {
            guard let renderer = guides[style] else { continue }
            renderer.layer.zPosition = 10 + CGFloat(index)
            renderer.layer.opacity = 0
            guideOpacity[style] = 0
            ground.addSublayer(renderer.layer)
        }
    }

    /// The pane's own still, not one drawn at tile size, whose 28 pt title bar would cover half a 25 pt
    /// tile.
    private var mockSources: GuideSources {
        GuideSources(still: { [weak self] id in self?.panes[id]?.image },
                     icon: { MockRole(rawValue: $0).flatMap { MockIcons.icon(for: $0) } },
                     name: MockNames.name(for:))
    }

    private func place(pointer location: Point?, cursor: MockPointer?, shown: Bool) {
        guard let location else {
            pointer.isHidden = true
            pointerShown = nil
            return
        }
        pointer.isHidden = false
        fade(pointer, to: shown ? 1 : 0, from: &pointerShown)
        let side = framing.mock(Self.pointerHeight)
        let origin = framing.mock(Rect(x: location.x, y: location.y, width: 0, height: 0))

        switch cursor?.shape ?? .arrow {
        case .arrow:
            pointer.path = Self.arrow(height: side)
            // A cursor's hotspot is its tip, and the tip is the path's top-left in a flipped-y layer.
            pointer.frame = CGRect(x: origin.minX, y: origin.minY - side,
                                   width: side * 0.62, height: side)
        case .resizeEW:
            // The hotspot of a two-headed arrow is its middle, so it straddles the edge it grabs.
            let width = side * 0.9
            pointer.path = Self.resizeEW(width: width, height: side * 0.5)
            pointer.frame = CGRect(x: origin.minX - width / 2, y: origin.minY - side * 0.25,
                                   width: width, height: side * 0.5)
        }

        // Pressed is the accent rather than a shrink, which would draw the cursor at a size it isn't.
        pointer.fillColor = cursor?.isPressed == true
            ? SettingsStyle.markInk : NSColor.white.cgColor
    }

    /// The macOS arrow's, in true points.
    private static let pointerHeight: Double = 20

    /// A path rather than a bitmap, which would be resampled twice.
    private static func arrow(height: CGFloat) -> CGPath {
        let w = height * 0.62
        let path = CGMutablePath()
        // Bottom-left origin, tip at the top left.
        path.move(to: CGPoint(x: 0, y: height))
        path.addLine(to: CGPoint(x: 0, y: height * 0.22))
        path.addLine(to: CGPoint(x: w * 0.30, y: height * 0.42))
        path.addLine(to: CGPoint(x: w * 0.50, y: 0))
        path.addLine(to: CGPoint(x: w * 0.72, y: height * 0.08))
        path.addLine(to: CGPoint(x: w * 0.52, y: height * 0.48))
        path.addLine(to: CGPoint(x: w, y: height * 0.44))
        path.closeSubpath()
        return path
    }

    private static func resizeEW(width w: CGFloat, height h: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let head = w * 0.22, bar = h * 0.3
        path.move(to: CGPoint(x: 0, y: h / 2))
        path.addLine(to: CGPoint(x: head, y: h))
        path.addLine(to: CGPoint(x: head, y: h / 2 + bar / 2))
        path.addLine(to: CGPoint(x: w - head, y: h / 2 + bar / 2))
        path.addLine(to: CGPoint(x: w - head, y: h))
        path.addLine(to: CGPoint(x: w, y: h / 2))
        path.addLine(to: CGPoint(x: w - head, y: 0))
        path.addLine(to: CGPoint(x: w - head, y: h / 2 - bar / 2))
        path.addLine(to: CGPoint(x: head, y: h / 2 - bar / 2))
        path.addLine(to: CGPoint(x: head, y: 0))
        path.closeSubpath()
        return path
    }

    private func reconcile(_ scene: Scene) {
        let live = Set(scene.windows.map(\.id))
        for id in Set(panes.keys).subtracting(live) {
            panes.removeValue(forKey: id)?.layer.removeFromSuperlayer()
        }
        for window in scene.windows {
            let pane = panes[window.id] ?? PaneLayer(role: window.role, scale: backingScale)
            panes[window.id] = pane
            let parent = scene.isFloat(window.id) ? ground : strip
            if pane.layer.superlayer !== parent { parent.addSublayer(pane.layer) }
        }
    }
}

/// Two layers, since `masksToBounds` would clip the shadow: the outer one casts it, and the inner one is
/// the window, rounded and clipping the still to its corners.
@MainActor
final class PaneLayer {

    var layer: CALayer { smear.layer }
    private let smear: SmearLayer
    private let outer = CALayer()
    private let body = CALayer()
    /// The still. Its own layer rather than `body.contents`, so a crop can place it at its captured
    /// size inside a body that is a different one.
    private let still = CALayer()

    private let role: MockRole
    private var scale: CGFloat
    private(set) var capturedSize: Size?

    var image: CGImage? { still.contents as! CGImage? }

    init(role: MockRole, scale: CGFloat) {
        self.role = role
        self.scale = scale
        smear = SmearLayer(hosting: outer)

        outer.contentsScale = scale
        outer.masksToBounds = false

        body.contentsScale = scale
        body.cornerCurve = .continuous
        body.masksToBounds = true
        body.backgroundColor = SettingsStyle.paneFill
        body.borderWidth = SettingsStyle.paneEdgeWidth
        body.borderColor = SettingsStyle.paneEdge
        outer.addSublayer(body)

        still.contentsScale = scale
        still.contentsGravity = .resize
        still.minificationFilter = .trilinear
        body.addSublayer(still)
    }

    /// Cross-fades, as the compositor does when the app catches up with its stand-in: without it the
    /// take never shows a distorted still ending.
    func capture(size: Size, projection: Projection) {
        guard size != capturedSize, !size.isEmpty else { return }
        let first = capturedSize == nil
        still.contents = MockContent.still(role: role, size: size, projection: projection, scale: scale)
        capturedSize = size
        guard !first else { return }
        let crossFade = CATransition()
        crossFade.type = .fade
        crossFade.duration = SettingsStyle.reRender
        still.add(crossFade, forKey: "re-render")
    }

    /// `frame` already carries `k`. `animation.window` decides only where the still goes: `stretch` fills,
    /// and `crop` holds it at its captured scale, top left.
    func place(_ frame: CGRect, focused: Bool, projection: Projection,
               animation: WindowAnimation = .stretch, blur: MotionBlur = .off) {
        smear.place(frame, blur: blur, scale: projection.mock(1))
        body.frame = CGRect(origin: .zero, size: frame.size)
        body.borderWidth = focused ? SettingsStyle.paneFocusEdgeWidth : SettingsStyle.paneEdgeWidth
        body.borderColor = focused ? SettingsStyle.paneFocusEdge : SettingsStyle.paneEdge

        switch animation {
        case .stretch:
            body.backgroundColor = SettingsStyle.paneFill
            still.frame = CGRect(origin: .zero, size: frame.size)
        case .crop:
            // Nothing paints where the still doesn't reach, so a shortfall reads as desktop showing
            // through.
            body.backgroundColor = nil
            let captured = capturedSize.map {
                CGSize(width: projection.mock($0.width), height: projection.mock($0.height))
            } ?? frame.size
            // Top-left in a layer that counts up from the bottom.
            still.frame = CGRect(x: 0, y: frame.height - captured.height,
                                 width: captured.width, height: captured.height)
        }

        // The compositor's own shadow, at mock scale. Its path is the rounded pane, since the outer
        // layer paints no alpha to cast from.
        WindowShadow.of(focused: focused).scaled(by: projection.mock(1)).apply(to: outer)
        let radius = min(projection.mock(SettingsStyle.paneRadius), min(frame.width, frame.height) / 4)
        body.cornerRadius = radius
        outer.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: frame.size),
                                  cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}
