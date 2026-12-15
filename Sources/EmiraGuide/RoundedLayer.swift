import AppKit
import QuartzCore
import EmiraCore

// `cornerRadius` is one number, and a tile pushed into the end of the ribbon takes the ribbon's curve
// on the side it touches and keeps its own elsewhere, so everything rounded inside the ribbon is a path.
//
// A `CAShapeLayer` has one path for its fill and its stroke, so it is the silhouette inset by half the
// line width: the stroke then lies inside the bounds, where a `borderWidth` would draw it.

enum TileContent: Equatable {
    case still(CGImage)
    case icon(CGImage)
    case blank
}

@MainActor
final class RoundedLayer {

    let layer = CAShapeLayer()

    private let contentsScale: CGFloat

    /// A shape layer's sublayers composite above its stroke, so this is kept clear of it: masked inside
    /// it, or padded away.
    private var picture: CALayer?
    /// Only a still wears one: a mask costs an offscreen pass, and an icon is inscribed clear of the
    /// corners.
    private var clip: CAShapeLayer?
    private var carried: TileContent = .blank

    private var drawn: (size: CGSize, corners: Corners, stroke: CGFloat)?

    init(contentsScale: CGFloat) {
        self.contentsScale = contentsScale
        layer.contentsScale = contentsScale
    }

    func style(fill: CGColor?, edge: CGColor?) {
        if layer.fillColor != fill { layer.fillColor = fill }
        if layer.strokeColor != edge { layer.strokeColor = edge }
    }

    func carry(_ content: TileContent) {
        guard content != carried else { return }
        carried = content

        switch content {
        case .blank:
            picture?.removeFromSuperlayer()
            picture = nil
            clip = nil
        case .still(let image):
            let picture = adoptedPicture()
            picture.contents = image
            picture.contentsGravity = .resize
            picture.mask = adoptedClip()
        case .icon(let image):
            let picture = adoptedPicture()
            picture.contents = image
            picture.contentsGravity = .resizeAspect
            picture.mask = nil
        }
        // A swap with no `place` after it fits itself to the shape already drawn.
        if let drawn { fitPicture(to: drawn.size, corners: drawn.corners, stroke: drawn.stroke) }
    }

    func place(_ frame: CGRect, corners: Corners, stroke: CGFloat = 0) {
        layer.frame = frame
        guard drawn?.size != frame.size || drawn?.corners != corners || drawn?.stroke != stroke else {
            return
        }
        drawn = (frame.size, corners, stroke)
        layer.lineWidth = stroke

        let bounds = CGRect(origin: .zero, size: frame.size)
        layer.path = Self.path(bounds.insetBy(dx: stroke / 2, dy: stroke / 2),
                               corners.inset(by: Double(stroke) / 2))
        fitPicture(to: frame.size, corners: corners, stroke: stroke)
    }

    private func fitPicture(to size: CGSize, corners: Corners, stroke: CGFloat) {
        guard let picture else { return }
        let bounds = CGRect(origin: .zero, size: size)
        switch carried {
        case .still:
            picture.frame = bounds
            clip?.frame = bounds
            // Inside the stroke, so the edge reads at its full width over a still.
            clip?.path = Self.path(bounds.insetBy(dx: stroke, dy: stroke),
                                   corners.inset(by: Double(stroke)))
        case .icon:
            // No flip needed: the rect is centred in this very size.
            let rect = GuideModel.placeholder(in: Size(width: size.width, height: size.height))
            picture.frame = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
        case .blank:
            break
        }
    }

    private func adoptedPicture() -> CALayer {
        if let picture { return picture }
        let built = CALayer()
        built.contentsScale = contentsScale
        built.minificationFilter = .trilinear
        layer.addSublayer(built)
        picture = built
        return built
    }

    private func adoptedClip() -> CAShapeLayer {
        if let clip { return clip }
        let built = CAShapeLayer()
        built.contentsScale = contentsScale
        clip = built
        return built
    }

    /// In bottom-left coordinates, so `Corners`' top pair, named as the eye sees it, goes at `maxY`.
    /// Radii must be within half the short side.
    private static func path(_ rect: CGRect, _ corners: Corners) -> CGPath {
        let path = CGMutablePath()
        guard rect.width > 0, rect.height > 0 else { return path }
        let (topLeft, topRight) = (CGFloat(corners.topLeft), CGFloat(corners.topRight))
        let (bottomLeft, bottomRight) = (CGFloat(corners.bottomLeft), CGFloat(corners.bottomRight))
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY - topLeft))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: topLeft)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: topRight)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                    tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: bottomRight)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                    tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: bottomLeft)
        path.closeSubpath()
        return path
    }
}
