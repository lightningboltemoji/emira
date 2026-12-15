import AppKit
import CoreGraphics
import QuartzCore
import Testing
import EmiraCore
@testable import EmiraGuide

@MainActor
@Suite struct CosmeticScaleTests {

    static let working = Rect(x: 0, y: 0, width: 1600, height: 1000)

    /// Enough that every part of either tree is drawn: a column rule, a stack rule, the viewport and
    /// the ring for the minimap, and a stacked column's superscript for the names.
    static func input() -> GuideInput {
        var frames: [WindowId: Rect] = [:]
        var columns: [GuideInput.Column] = []
        var x = 0.0
        for (index, stack) in [[UInt64(1)], [2, 3], [4]].enumerated() {
            let share = working.height / Double(stack.count)
            for (row, id) in stack.enumerated() {
                frames[WindowId(id)] = Rect(x: x, y: Double(row) * share, width: 520, height: share)
            }
            x += 540
            columns.append(GuideInput.Column(id: ColumnId(UInt64(index + 1)),
                                             windows: stack.map {
                                                 GuideInput.Window(id: WindowId($0),
                                                                   bundleId: "com.test.app")
                                             }))
        }
        return GuideInput(workingArea: working, columns: columns, frames: frames, focus: WindowId(2))
    }

    static func settings() -> GuideSettings {
        GuideSettings(preview: PreviewGuideSettings(enabled: true, content: .icons,
                                                    position: .topRight, width: 0.4, span: 2,
                                                    gap: 24, duration: 1),
                      names: NamesGuideSettings(enabled: true, position: .bottomCenter, width: 1,
                                                gap: 24, fontSize: 12))
    }

    /// A `CAShapeLayer` keeps its curve in a `CGPath`, so the path's own box is measured rather than a
    /// stored radius: that is the number that would silently fail to scale.
    static func measured(_ layer: CALayer) -> [Double] {
        var numbers = [Double(layer.frame.minX), Double(layer.frame.minY),
                       Double(layer.frame.width), Double(layer.frame.height),
                       Double(layer.cornerRadius), Double(layer.borderWidth)]
        if let shape = layer as? CAShapeLayer {
            numbers.append(Double(shape.lineWidth))
            let box = shape.path?.boundingBoxOfPath ?? .zero
            numbers += [Double(box.minX), Double(box.minY), Double(box.width), Double(box.height)]
        }
        if let text = layer as? CATextLayer { numbers.append(Double(text.fontSize)) }
        for sublayer in layer.sublayers ?? [] { numbers += measured(sublayer) }
        return numbers
    }

    static func drawing(_ style: GuideStyle) -> GuideDrawing {
        GuideDrawing.of(style, input: input(), settings: settings(), face: GuideTypeface.face)!
    }

    static func rendered(_ style: GuideStyle, at scale: Double) -> any GuideRenderer {
        let renderer = style.renderer(contentsScale: 2)
        renderer.draw(drawing(style), settings: settings(), scale: scale, palette: .system,
                      sources: GuideSources())
        return renderer
    }

    @Test(arguments: GuideStyle.allCases, [0.25, 0.5, 2.0])
    func everyLengthInTheTreeIsTheSameGuideTimesTheScale(_ style: GuideStyle, _ k: Double) {
        let lifeSize = Self.measured(Self.rendered(style, at: 1).layer)
        let scaled = Self.measured(Self.rendered(style, at: k).layer)

        #expect(lifeSize.count == scaled.count)
        #expect(lifeSize.contains { $0 > 0 })
        for (life, drawn) in zip(lifeSize, scaled) {
            #expect(abs(drawn - life * k) < 1e-9, "\(style): \(life) × \(k) drew \(drawn)")
        }
    }

    @Test func theRibbonsFrameThinsWithTheRibbon() {
        let lifeSize = Self.rendered(.preview, at: 1).layer
        let quarter = Self.rendered(.preview, at: 0.25).layer
        #expect(lifeSize.borderWidth == 1)
        #expect(abs(quarter.borderWidth - 0.25) < 1e-9)
        #expect(abs(quarter.cornerRadius - lifeSize.cornerRadius / 4) < 1e-9)
    }

    @Test(arguments: GuideStyle.allCases)
    func thePanelIsScreenPointsWhateverTheGuideIsDrawnAt(_ style: GuideStyle) {
        let panel = Self.drawing(style).panel
        #expect(abs(Self.rendered(style, at: 1).layer.bounds.width - panel.width) < 1e-9)
        #expect(abs(Self.rendered(style, at: 0.25).layer.bounds.width - panel.width / 4) < 1e-9)
    }
}
