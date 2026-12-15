import AppKit
import QuartzCore
import EmiraCore

@MainActor public final class PreviewGuideRenderer: GuideRenderer {

    public let style: GuideStyle = .preview

    public let layer: CALayer = CALayer()

    private let viewport: RoundedLayer
    private let ring: RoundedLayer
    private var tiles: [WindowId: RoundedLayer] = [:]
    /// Pooled by count: a boundary has no identity to key on.
    private var separators: [CALayer] = []

    private let contentsScale: CGFloat
    private var painted: GuidePalette?

    public init(contentsScale: CGFloat) {
        self.contentsScale = contentsScale
        layer.contentsScale = contentsScale
        layer.masksToBounds = true

        viewport = RoundedLayer(contentsScale: contentsScale)
        layer.addSublayer(viewport.layer)
        ring = RoundedLayer(contentsScale: contentsScale)
        layer.addSublayer(ring.layer)
    }

    /// `sources` is asked for every tile, every frame: a still reaches the cache only when its cover
    /// comes down, after its tile was built.
    public func draw(_ drawing: GuideDrawing, settings: GuideSettings, scale: Double,
                     palette: GuidePalette, sources: GuideSources) {
        guard case .preview(let layout) = drawing else { return }
        let metrics = Metrics(scale: scale, panel: layout.panel)

        CATransaction.begin()
        // `contents` would animate too, which is why the pool is reconciled inside the transaction.
        CATransaction.setDisableActions(true)
        restyle(to: palette)
        reconcile(layout.tiles, content: settings.preview.content, sources: sources)

        layer.bounds = CGRect(origin: .zero, size: metrics.drawnSize)
        if layer.cornerRadius != metrics.panelRadius { layer.cornerRadius = metrics.panelRadius }
        layer.borderWidth = metrics.panelEdgeWidth

        for tile in layout.tiles {
            tiles[tile.window]?.place(metrics.local(tile.rect), corners: metrics.corners(tile.rect))
        }
        fitSeparators(to: layout.separators.count, palette: palette)
        for (line, rect) in zip(separators, layout.separators) {
            // Fattened on both axes: the half width gained at each end closes the joint where two meet.
            line.frame = metrics.local(rect).insetBy(dx: -metrics.separatorWidth / 2,
                                                     dy: -metrics.separatorWidth / 2)
        }
        viewport.place(metrics.local(layout.viewport), corners: metrics.corners(layout.viewport),
                       stroke: metrics.viewportEdgeWidth)
        ring.layer.isHidden = layout.ring == nil
        if let rect = layout.ring {
            ring.place(metrics.local(rect), corners: metrics.corners(rect), stroke: metrics.ringWidth)
        }
        CATransaction.commit()
    }

    /// A tile is kept until its window leaves the strip, for its shape cache: a frame that only moves it
    /// rebuilds no path.
    private func reconcile(_ wanted: [GuideTile], content: GuideContent, sources: GuideSources) {
        let live = Set(wanted.map(\.window))
        for id in Set(tiles.keys).subtracting(live) {
            tiles.removeValue(forKey: id)?.layer.removeFromSuperlayer()
        }
        for tile in wanted {
            let shape = tiles[tile.window] ?? build(tile.window)
            shape.carry(picture(of: tile, content: content, from: sources))
        }
    }

    private func picture(of tile: GuideTile, content: GuideContent,
                         from sources: GuideSources) -> TileContent {
        if content == .stills, let image = sources.still(tile.window) { return .still(image) }
        if let icon = sources.icon(tile.bundleId) { return .icon(icon) }
        return .blank
    }

    /// No edge: the separator between two tiles is drawn once for both.
    private func build(_ id: WindowId) -> RoundedLayer {
        let shape = RoundedLayer(contentsScale: contentsScale)
        shape.style(fill: painted?.tileFill, edge: nil)
        tiles[id] = shape
        // Tiles never overlap, so all that matters is that they sit between the separators and the ring.
        layer.insertSublayer(shape.layer, below: ring.layer)
        return shape
    }

    /// New lines go in directly above the viewport, so they stay under the tiles however the pool above
    /// them comes and goes.
    private func fitSeparators(to count: Int, palette: GuidePalette) {
        while separators.count > count { separators.removeLast().removeFromSuperlayer() }
        while separators.count < count {
            let line = CALayer()
            line.contentsScale = contentsScale
            line.backgroundColor = palette.separator
            separators.append(line)
            layer.insertSublayer(line, above: viewport.layer)
        }
    }

    private func restyle(to palette: GuidePalette) {
        guard painted != palette else { return }
        painted = palette
        layer.backgroundColor = palette.panelFill
        layer.borderColor = palette.panelEdge
        viewport.style(fill: nil, edge: palette.viewportEdge)
        ring.style(fill: nil, edge: palette.ring)
        for tile in tiles.values { tile.style(fill: palette.tileFill, edge: nil) }
        for line in separators { line.backgroundColor = palette.separator }
    }

    private struct Metrics {
        let scale: Double
        /// In guide points, unscaled.
        let panel: Rect

        var drawnSize: CGSize {
            CGSize(width: panel.width * scale, height: panel.height * scale)
        }

        /// At most a quarter of the short side, so a small guide reads as a rounded rectangle and not as
        /// a lozenge.
        var radius: Double { min(Self.panelRadius, min(panel.width, panel.height) / 4) }

        var panelRadius: CGFloat { CGFloat(radius * scale) }
        var panelEdgeWidth: CGFloat { CGFloat(Self.panelEdgeWidth * scale) }
        var separatorWidth: CGFloat { CGFloat(Self.separatorWidth * scale) }
        var viewportEdgeWidth: CGFloat { CGFloat(Self.viewportEdgeWidth * scale) }
        var ringWidth: CGFloat { CGFloat(Self.ringWidth * scale) }

        /// A panel-local (top-left) rect in the ribbon's own (bottom-left) coordinates, at `scale`.
        func local(_ rect: Rect) -> CGRect {
            CGRect(x: rect.minX * scale, y: (panel.height - rect.maxY) * scale,
                   width: rect.width * scale, height: rect.height * scale)
        }

        /// Rounded to the inner edge of the ribbon's curve, a border's width in and a border's width
        /// tighter: that is the line a tile is held off.
        func corners(_ rect: Rect) -> Corners {
            let inner = Rect(origin: .zero, size: panel.size)
                .insetBy(dx: Self.panelEdgeWidth, dy: Self.panelEdgeWidth)
            return GuideModel.corners(of: rect, in: inner, radius: Self.tileRadius,
                                      outer: radius - Self.panelEdgeWidth)
                .scaled(by: scale)
        }

        /// Generous, so the guide reads as one object rather than as a rectangle with rectangles in it.
        static let panelRadius: Double = 20
        /// A tile's own curve, away from the ribbon's corners.
        static let tileRadius: Double = 4

        static let panelEdgeWidth: Double = 1
        /// One device pixel at 2×, and lighter than the edge: rules as heavy as the frame read as a cage.
        static let separatorWidth: Double = 0.5
        static let viewportEdgeWidth: Double = 1
        static let ringWidth: Double = 1.5
    }
}
