import AppKit
import QuartzCore

@MainActor
final class Stage: NSView {

    enum Placement {
        case seated
        case lifted

        var scale: CGFloat {
            switch self {
            case .seated: return 1
            case .lifted: return SettingsStyle.liftedScale
            }
        }

        /// What the scrim windows are worth at this placement.
        var alpha: CGFloat {
            switch self {
            case .seated: return 1
            case .lifted: return 0
            }
        }
    }

    let desktop: DesktopView
    let slab: ControlSlab

    private(set) var placement: Placement = .seated

    /// The stage is exactly the stack's bounds, so its middle is the zoom's fixed point.
    init(desktop: DesktopView, slab: ControlSlab) {
        self.desktop = desktop
        self.slab = slab
        let width = max(desktop.mockSize.width, slab.frame.width)
        let height = desktop.mockSize.height + SettingsStyle.stackGap + slab.frame.height
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: width, height: height)))
        wantsLayer = true

        desktop.frame = CGRect(x: ((width - desktop.mockSize.width) / 2).rounded(),
                               y: (height - desktop.mockSize.height).rounded(),
                               width: desktop.mockSize.width, height: desktop.mockSize.height)
        slab.frame = CGRect(x: ((width - slab.frame.width) / 2).rounded(), y: 0,
                            width: slab.frame.width, height: slab.frame.height)
        addSubview(desktop)
        addSubview(slab)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// A click in the gap between the monitor and the slab belongs to the blur behind.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    func move(to placement: Placement, over duration: TimeInterval = 0) {
        guard let layer else { return }
        let from = self.placement
        self.placement = placement
        layer.transform = Self.zoom(placement.scale, size: bounds.size, anchor: layer.anchorPoint)
        guard duration > 0, from != placement else {
            return layer.removeAnimation(forKey: Self.travelKey)
        }
        let travel = CABasicAnimation(keyPath: "transform")
        travel.fromValue = Self.zoom(from.scale, size: bounds.size, anchor: layer.anchorPoint)
        travel.duration = duration
        travel.timingFunction = SettingsStyle.presentCurve
        layer.add(travel, forKey: Self.travelKey)
    }

    private static let travelKey = "placement"

    /// Scales about the middle whatever the anchor: an AppKit backing layer anchors at its origin.
    static func zoom(_ scale: CGFloat, size: CGSize, anchor: CGPoint) -> CATransform3D {
        let dx = (0.5 - anchor.x) * size.width
        let dy = (0.5 - anchor.y) * size.height
        var transform = CATransform3DMakeTranslation(dx, dy, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -dx, -dy, 0)
    }
}
