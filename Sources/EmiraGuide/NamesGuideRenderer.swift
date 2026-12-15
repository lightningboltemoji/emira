import AppKit
import QuartzCore
import EmiraCore

@MainActor public final class NamesGuideRenderer: GuideRenderer {

    public let style: GuideStyle = .names

    public let layer: CALayer = CALayer()

    /// The chip jumps rather than travels: a cell's place comes from its text, which the core can't know.
    private let focus: RoundedLayer
    /// Pooled by position, since a cell has no identity of its own.
    private var cells: [(label: CATextLayer, count: CATextLayer)] = []

    private let contentsScale: CGFloat
    private var painted: GuidePalette?

    public init(contentsScale: CGFloat) {
        self.contentsScale = contentsScale
        layer.contentsScale = contentsScale
        layer.masksToBounds = true

        focus = RoundedLayer(contentsScale: contentsScale)
        layer.addSublayer(focus.layer)
    }

    public func draw(_ drawing: GuideDrawing, settings: GuideSettings, scale: Double,
                     palette: GuidePalette, sources: GuideSources) {
        guard case .names(let model) = drawing else { return }
        // The size the cells were packed for, not the setting's: a face a fraction off would overflow them.
        let metrics = model.metrics
        let type = GuideTypeface.font(size: metrics.fontSize * scale)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        restyle(to: palette)
        fitCells(to: model.cells.count)

        layer.bounds = CGRect(origin: .zero, size: CGSize(width: model.panel.width * scale,
                                                          height: model.panel.height * scale))
        layer.cornerRadius = CGFloat((Self.cellRadius(metrics) + metrics.padding) * scale)

        let focused = model.cells.first(where: \.isFocused)
        focus.layer.isHidden = focused == nil
        if let cell = focused {
            focus.place(local(cell.rect, in: model.panel, scale: scale),
                        corners: .uniform(Self.cellRadius(metrics) * scale))
        }
        for (runs, cell) in zip(cells, model.cells) {
            set(runs.label, to: cell.label, at: cell.labelRect,
                in: model.panel, scale: scale, type: type,
                colour: cell.isFocused ? palette.labelFocused : palette.label)
            set(runs.count, to: cell.count, at: cell.countRect,
                in: model.panel, scale: scale, type: type,
                colour: cell.isFocused ? palette.labelFocused : palette.label)
        }
        CATransaction.commit()
    }

    private func set(_ text: CATextLayer, to string: String, at rect: Rect, in panel: Rect,
                     scale: Double, type: NSFont, colour: CGColor) {
        text.isHidden = string.isEmpty
        text.frame = local(rect, in: panel, scale: scale)
        text.font = type
        text.fontSize = type.pointSize
        text.foregroundColor = colour
        if text.string as? String != string { text.string = string }
    }

    /// Reads as a chip rather than a pill. The ribbon's radius adds the padding to it, so the two curves
    /// are concentric.
    private static func cellRadius(_ metrics: NamesModel.Metrics) -> Double {
        0.4 * metrics.fontSize
    }

    /// A panel-local (top-left) rect in the ribbon's own (bottom-left) coordinates, at `scale`.
    private func local(_ rect: Rect, in panel: Rect, scale: Double) -> CGRect {
        CGRect(x: rect.minX * scale, y: (panel.height - rect.maxY) * scale,
               width: rect.width * scale, height: rect.height * scale)
    }

    /// New cells go in above the chip, so the focused label draws over its fill. Only the name truncates:
    /// a count cut short would misreport the column's depth.
    private func fitCells(to count: Int) {
        while cells.count > count {
            let last = cells.removeLast()
            last.label.removeFromSuperlayer()
            last.count.removeFromSuperlayer()
        }
        while cells.count < count {
            cells.append((label: run(truncates: true), count: run(truncates: false)))
        }
    }

    private func run(truncates: Bool) -> CATextLayer {
        let text = CATextLayer()
        text.contentsScale = contentsScale
        text.alignmentMode = .left
        text.truncationMode = truncates ? .end : .none
        text.isWrapped = false
        layer.addSublayer(text)
        return text
    }

    private func restyle(to palette: GuidePalette) {
        guard painted != palette else { return }
        painted = palette
        layer.backgroundColor = palette.panelFill
        layer.borderColor = palette.panelEdge
        layer.borderWidth = 0
        focus.style(fill: palette.focusFill, edge: nil)
    }
}
