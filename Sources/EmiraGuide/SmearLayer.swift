import CoreImage
import QuartzCore
import EmiraMotion

// `CIMotionBlur`'s `inputRadius` is a Gaussian σ in the layer's own points, so no backing scale belongs
// on it. Its output is clipped to the layer's bounds, hence the margin, and any filter costs an offscreen
// pass whatever its radius, hence none at rest.

@MainActor
public final class SmearLayer {
    public let layer = CALayer()
    /// Inset in `layer` by the margin; the host owns its contents.
    public let content: CALayer

    public static let margin: CGFloat = CGFloat(Smear.maxSigma) * 3 + CGFloat(WindowShadow.maxReach)
    private static let filterName = "smear"

    private var smear = Smear()
    private var lastAnchor: CGPoint?
    private var lastPlacedAt: CFTimeInterval?

    public init(hosting content: CALayer) {
        self.content = content
        layer.addSublayer(content)
    }

    /// `frame` is in the host's y-up points, at `scale`. The step is the top-left's, so a resize anchored
    /// there isn't motion.
    public func place(_ frame: CGRect, blur: MotionBlur, scale: CGFloat = 1) {
        let margin = Self.margin * scale
        layer.frame = frame.insetBy(dx: -margin, dy: -margin)
        content.frame = CGRect(origin: CGPoint(x: margin, y: margin), size: frame.size)

        let anchor = CGPoint(x: frame.minX, y: frame.maxY)   // the top-left, y up
        let now = CACurrentMediaTime()
        let step = lastAnchor.map { CGVector(dx: anchor.x - $0.x, dy: anchor.y - $0.y) } ?? .zero
        let elapsed = lastPlacedAt.map { now - $0 } ?? 0
        lastAnchor = anchor
        lastPlacedAt = now

        guard let sigma = smear.advance(step: hypot(step.dx, step.dy), elapsed: elapsed,
                                        blur: blur, scale: scale) else {
            if layer.filters != nil { layer.filters = nil }
            return
        }
        if layer.filters == nil {
            guard let filter = CIFilter(name: "CIMotionBlur") else { return }
            filter.name = Self.filterName
            layer.filters = [filter]
        }
        // Through the key path, never on the filter object: mutating an installed filter is undefined.
        layer.setValue(sigma, forKeyPath: "filters.\(Self.filterName).inputRadius")
        layer.setValue(atan2(step.dy, step.dx), forKeyPath: "filters.\(Self.filterName).inputAngle")
    }

    /// The next placement starts the steps rather than being one: a teleport isn't motion.
    public func forget() {
        lastAnchor = nil
        lastPlacedAt = nil
        smear = Smear()
        if layer.filters != nil { layer.filters = nil }
    }
}
