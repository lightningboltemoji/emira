import AppKit
import QuartzCore
import EmiraCore
import EmiraGuide

/// A window near the tarp that it doesn't draw over: its shadow is drawn into the patch and its
/// silhouette cut out of it.
public struct TarpNeighbour: Equatable, Sendable {
    public let frame: Rect
    public let cornerRadius: Double
    /// Whether it casts the key window's shadow rather than every other window's.
    public let isFocused: Bool

    public init(frame: Rect, cornerRadius: Double, isFocused: Bool) {
        self.frame = frame
        self.cornerRadius = cornerRadius
        self.isFocused = isFocused
    }
}

public struct TarpCut: Equatable, Sendable {
    /// In whole points.
    public let region: Rect
    public let concealed: Set<CGWindowID>
    public let neighbours: [TarpNeighbour]
    public let feather: EdgeInsets

    public init(region: Rect, concealed: Set<CGWindowID>, neighbours: [TarpNeighbour],
                feather: EdgeInsets) {
        self.region = region
        self.concealed = concealed
        self.neighbours = neighbours
        self.feather = feather
    }

    /// `nil` where no parked window stands in its slot.
    @MainActor
    static func cut(for tarp: Tarp,
                    over stacked: [(window: WindowId?, pane: StackedWindow)],
                    on display: Rect,
                    within strip: Rect,
                    corner: @MainActor (WindowId?, CGWindowID) -> CornerReading? = { _, _ in nil })
        -> TarpCut? {
        func parked(_ entry: (window: WindowId?, pane: StackedWindow)) -> Bool {
            guard let id = entry.window, let slot = tarp.slots[id] else { return false }
            let at = entry.pane.frame.origin
            return abs(at.x - slot.minX) <= Tolerance.identity && abs(at.y - slot.minY) <= Tolerance.identity
        }
        let nubs = stacked.filter(parked)
        let shown = nubs.compactMap { $0.pane.frame.intersection(display) }
        guard let first = shown.first else { return nil }

        // With no focus named, any parked window may be macOS's key window: a workspace with nothing on
        // it leaves the key window where it was.
        let keyMayBeParked = tarp.focused == nil || nubs.contains { $0.window == tarp.focused }
        let reach = keyMayBeParked ? WindowShadow.focused.reach : WindowShadow.unfocused.reach
        let padded = shown.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -reach, dy: -reach)
        guard let clipped = padded.intersection(display)?.intersection(strip) else { return nil }
        let region = Rect(x: clipped.minX.rounded(.down), y: clipped.minY.rounded(.down),
                          width: clipped.maxX.rounded(.up) - clipped.minX.rounded(.down),
                          height: clipped.maxY.rounded(.up) - clipped.minY.rounded(.down))

        let concealed = Set(nubs.map(\.pane.number))
        let neighbours = stacked.compactMap { entry -> TarpNeighbour? in
            guard !concealed.contains(entry.pane.number) else { return nil }
            let focused = entry.window != nil && entry.window == tarp.focused
            let shadow = WindowShadow.of(focused: focused)
            guard entry.pane.frame.insetBy(dx: -shadow.reach, dy: -shadow.reach).intersects(region)
            else { return nil }
            let radius = corner(entry.window, entry.pane.number)?.radius ?? Scrims.fallbackCornerRadius
            return TarpNeighbour(frame: entry.pane.frame, cornerRadius: radius, isFocused: focused)
        }
        let edge = TarpWindow.feather
        let feather = EdgeInsets(top: region.minY > display.minY ? edge : 0,
                                 left: region.minX > display.minX ? edge : 0,
                                 bottom: region.maxY < display.maxY ? edge : 0,
                                 right: region.maxX < display.maxX ? edge : 0)
        return TarpCut(region: region, concealed: concealed, neighbours: neighbours, feather: feather)
    }
}

@MainActor
public protocol TarpSurface: AnyObject {
    func setCut(_ cut: TarpCut?)
    /// The strip as it is, not frosted or shaded. With none, nothing is drawn.
    func setDesktop(_ image: CGImage?)
    func retire()
}

@MainActor
public final class TarpWindow: NSObject, TarpSurface {

    public nonisolated static let level = ScrimWindow.level

    /// Room inside the lot's edge for a nub four lanes deep and the key window's shadow past it
    /// (`WindowShadow.maxReach`).
    static let band: Double = 96

    /// macOS draws a window's dark rim just outside its frame, and the hole leaves it live.
    static let rim: Double = 1.25

    /// Enough that a shadow's tail reaching past the patch meets the desktop without a step.
    static let feather: Double = 10

    /// Under 1, or the nubs beneath read as occluded and their apps may stop drawing them. Never faded,
    /// so it needn't sit as low as a cover's.
    static let showingAlpha: CGFloat = 0.999

    private let geometry: ScreenGeometry
    private let strip: Rect
    private let window: NSWindow
    private let root: CALayer
    private let body: CALayer
    private let photo: CALayer
    private let holes: CAShapeLayer
    private let extent: CAGradientLayer
    private let fadeDown: CAGradientLayer
    private let scale: CGFloat

    private var cut: TarpCut?
    private var desktop: CGImage?
    private var casters: [CALayer] = []

    /// `strip` is in whole points, and the photograph it's handed is of exactly that.
    public init(strip: Rect, scale: CGFloat, geometry: ScreenGeometry) {
        self.geometry = geometry
        self.strip = strip
        self.scale = scale

        let frame = geometry.cocoa(strip)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = TarpWindow.level
        window.collectionBehavior = [.stationary, .ignoresCycle]
        window.animationBehavior = .none
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        // A nub is still a grab handle under the patch.
        window.ignoresMouseEvents = true

        let bounds = CGRect(origin: .zero, size: frame.size)
        let view = NSView(frame: bounds)
        view.wantsLayer = true
        root = view.layer ?? CALayer()
        root.contentsScale = scale

        body = CALayer()
        body.frame = bounds
        photo = CALayer()
        photo.frame = bounds
        photo.contentsScale = scale
        photo.contentsGravity = .resize
        body.addSublayer(photo)
        holes = CAShapeLayer()
        holes.frame = bounds
        holes.fillRule = .evenOdd
        body.mask = holes
        root.addSublayer(body)

        extent = CAGradientLayer()
        extent.startPoint = CGPoint(x: 0, y: 0.5)
        extent.endPoint = CGPoint(x: 1, y: 0.5)
        fadeDown = CAGradientLayer()
        // Bottom to top: a layer here is not flipped, so `y = 0` is the patch's lower edge.
        fadeDown.startPoint = CGPoint(x: 0.5, y: 0)
        fadeDown.endPoint = CGPoint(x: 0.5, y: 1)
        extent.mask = fadeDown
        root.mask = extent

        super.init()
        window.contentView = view
        // Ordered in now and left in forever, or the system's show-animation pops the first time it is on.
        window.orderFrontRegardless()
    }

    public func setDesktop(_ image: CGImage?) {
        desktop = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        photo.contents = image
        CATransaction.commit()
        present()
    }

    public func setCut(_ cut: TarpCut?) {
        guard cut != self.cut else { return }
        self.cut = cut
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let cut { draw(cut) }
        CATransaction.commit()
        present()
    }

    public func retire() {
        cut = nil
        window.orderOut(nil)
    }

    /// A gate, flipped at once: a patch moves with the nubs, which never fade.
    private func present() {
        window.alphaValue = cut != nil && desktop != nil ? Self.showingAlpha : 0
    }

    private func draw(_ cut: TarpCut) {
        let local = { (rect: Rect) in self.geometry.local(rect, within: self.strip) }
        let region = local(cut.region)

        extent.frame = region
        Self.fade(extent, in: cut.feather.left, out: cut.feather.right, across: region.width)
        fadeDown.frame = CGRect(origin: .zero, size: region.size)
        Self.fade(fadeDown, in: cut.feather.bottom, out: cut.feather.top, across: region.height)

        for caster in casters { caster.removeFromSuperlayer() }
        casters = []
        let mask = CGMutablePath()
        mask.addRect(holes.bounds)
        for neighbour in cut.neighbours {
            let frame = local(neighbour.frame)
            let corner = CGFloat(neighbour.cornerRadius)
            let shadow = WindowShadow.of(focused: neighbour.isFocused)
            // Only the silhouette near the patch casts into it: a window's far edges are past its reach.
            let near = region.insetBy(dx: -2 * shadow.reach, dy: -2 * shadow.reach)
            let silhouette = CGPath(roundedRect: frame, cornerWidth: corner, cornerHeight: corner,
                                    transform: nil)
            let caster = CALayer()
            caster.frame = holes.bounds
            caster.contentsScale = scale
            shadow.apply(to: caster)
            caster.shadowPath = silhouette.intersection(CGPath(rect: near, transform: nil))
            body.addSublayer(caster)
            casters.append(caster)

            let rim = CGFloat(Self.rim)
            mask.addPath(CGPath(roundedRect: frame.insetBy(dx: -rim, dy: -rim),
                                cornerWidth: corner + rim, cornerHeight: corner + rim, transform: nil))
        }
        holes.path = mask
    }

    /// An edge with no fade gets no clear stop at all, so it's solid to its last pixel: that edge is the
    /// display's, and the nubs stand against it.
    private static func fade(_ layer: CAGradientLayer, in start: Double, out end: Double,
                             across length: CGFloat) {
        let n = max(Double(length), 1)
        let clear = NSColor.clear.cgColor, solid = NSColor.black.cgColor
        var stops: [(CGColor, Double)] = start > 0 ? [(clear, 0), (solid, min(start / n, 0.5))]
                                                   : [(solid, 0)]
        stops += end > 0 ? [(solid, max(1 - end / n, 0.5)), (clear, 1)] : [(solid, 1)]
        layer.colors = stops.map(\.0)
        layer.locations = stops.map { NSNumber(value: $0.1) }
    }
}
