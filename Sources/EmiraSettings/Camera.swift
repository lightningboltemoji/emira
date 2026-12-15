import EmiraCore
import EmiraMotion

/// What the mock looks at, resolved against the set as it stands, so a framing follows focus.
public enum Camera: Sendable, Equatable {

    case wide

    /// The focused column with `slack` of its own width spare each side, at one window's height.
    case seams(slack: Double)

    case stack

    /// The seam inside the focused column, at one window's height centred on it.
    case stackSeam

    case guidePanel(GuideStyle)

    /// One guide and the two working-area edges its `gap` is measured from.
    case guideCorner(GuideStyle)

    /// The rect the frame must contain, in true display points, or `nil` for the whole display.
    func subject(of state: PreviewState) -> Rect? {
        switch self {
        case .wide:
            return nil
        case .seams(let slack):
            guard let column = state.focusedColumnFrame, let window = state.focusFrame else { return nil }
            let margin = column.width * slack
            return Rect(x: column.minX - margin, y: window.minY,
                        width: column.width + margin * 2, height: window.height)
        case .stack:
            return state.focusedColumnFrame
        case .stackSeam:
            guard let column = state.focusedColumnFrame, let seam = state.stackSeam,
                  let window = state.focusFrame else { return state.focusedColumnFrame }
            return Rect(x: column.minX, y: seam.midY - window.height / 2,
                        width: column.width, height: window.height)

        case .guidePanel(let style):
            return state.guide(style)?.panel

        case .guideCorner(let style):
            guard let panel = state.guide(style)?.panel else { return nil }
            let area = state.workingArea
            // Stretched to the corner rather than unioned with it: `Rect.union` ignores an empty operand.
            let corner = Point(x: panel.midX < area.midX ? area.minX : area.maxX,
                               y: panel.midY < area.midY ? area.minY : area.maxY)
            return Rect(x: min(panel.minX, corner.x), y: min(panel.minY, corner.y),
                        width: abs(max(panel.maxX, corner.x) - min(panel.minX, corner.x)),
                        height: abs(max(panel.maxY, corner.y) - min(panel.minY, corner.y)))
        }
    }

    /// How close this camera may go, as a scale: `1` is life size.
    var maximumScale: Double {
        switch self {
        case .guidePanel(.preview):
            // Nothing read on this panel is a length. Its `gap` is framed by `guideCorner`, which keeps
            // the cap.
            return Self.readable
        case .guidePanel(.names):
            // Type is a length: at the cap, `font-size = 12` draws twelve points.
            return 1
        case .wide, .seams, .stack, .stackSeam, .guideCorner:
            return 1
        }
    }

    /// Enough to tell an icon from a still and eight tiles from three.
    static let readable: Double = 1.6

    public func frame(of state: PreviewState, in projection: Projection) -> Rect {
        Self.frame(containing: subject(of: state), display: projection.displayFrame,
                   lifeSize: projection.lifeSizeWidth, maximumScale: maximumScale)
    }

    /// The nearest rect to `wanted` in the display's shape, inside the display and no closer than
    /// `maximumScale`. It grows and never crops, since the subject is what the value is measured against.
    static func frame(containing wanted: Rect?, display: Rect,
                      lifeSize: Double, maximumScale: Double = 1) -> Rect {
        guard let wanted, !display.size.isEmpty else { return display }
        // Clipped first, so the frame centres on what there is to look at; a subject running off the
        // edge is ordinary.
        guard let subject = wanted.intersection(display), !subject.size.isEmpty else { return display }
        let aspect = display.width / display.height

        var width = max(subject.width, subject.height * aspect)
        width = max(width, lifeSize / max(maximumScale, 1e-9))
        width = min(width, display.width)
        let height = min(width / aspect, display.height)
        // The height clamp can only have shortened the frame, which would crop; widening back keeps the
        // shape and the containment together.
        let fitted = Size(width: max(width, height * aspect), height: height)

        let x = min(max(subject.midX - fitted.width / 2, display.minX), display.maxX - fitted.width)
        let y = min(max(subject.midY - fitted.height / 2, display.minY), display.maxY - fitted.height)
        return Rect(x: x, y: y, width: fitted.width, height: fitted.height)
    }
}

/// What the mock draws where the geometry alone would show nothing, as at `outer-gap = 0`.
public enum Mark: Sendable, Equatable {
    case outerGap(Edge)

    public enum Edge: String, Sendable, Equatable, CaseIterable {
        case top, left, bottom, right
    }

    public enum Drawn: Sendable, Equatable {
        /// The gutter, filled, the whole length of its side; a hairline at `0`.
        case gutter(Rect)
        /// A short accent stroke on the viewport edge a column edge has just landed on.
        case flush(Rect)

        public var rect: Rect {
            switch self {
            case .gutter(let rect), .flush(let rect): return rect
            }
        }
    }

    static func flushTick(on edge: Edge, contentArea: Rect) -> Rect {
        Rect(x: edge == .right ? contentArea.maxX : contentArea.minX,
             y: contentArea.maxY - tickLength, width: 0, height: tickLength)
    }

    static let tickLength: Double = 56

    /// Zero thick at `0`, which the view gives a point to.
    func band(workingArea: Rect, gaps: EdgeInsets) -> Rect {
        let area = workingArea
        switch self {
        case .outerGap(.top):
            return Rect(x: area.minX, y: area.minY, width: area.width, height: gaps.top)
        case .outerGap(.bottom):
            return Rect(x: area.minX, y: area.maxY - gaps.bottom, width: area.width,
                        height: gaps.bottom)
        case .outerGap(.left):
            return Rect(x: area.minX, y: area.minY, width: gaps.left, height: area.height)
        case .outerGap(.right):
            return Rect(x: area.maxX - gaps.right, y: area.minY, width: gaps.right,
                        height: area.height)
        }
    }
}

/// A position animator rather than `RectAnimator`'s displacement: a retarget mid-pan keeps the speed, so
/// crossing three rows reads as one move of the lens.
struct CameraTravel: Sendable, Equatable {

    /// Critically damped, settling a 900 pt pan to half a point in 380 ms: `(1 + u)e^(−u) = ε/D` gives
    /// `u ≈ 9`, so `ω ≈ 23.7` and `k = ω² ≈ 560`.
    static let curve = SpringParams(stiffness: 560, dampingRatio: 1)

    private var x: Animator
    private var y: Animator
    private var width: Animator
    private var height: Animator

    init(_ frame: Rect) {
        x = Animator(value: frame.minX, params: Self.curve)
        y = Animator(value: frame.minY, params: Self.curve)
        width = Animator(value: frame.width, params: Self.curve)
        height = Animator(value: frame.height, params: Self.curve)
    }

    var current: Rect {
        Rect(x: x.current, y: y.current, width: width.current, height: height.current)
    }

    mutating func retarget(to frame: Rect) {
        x.retarget(to: frame.minX)
        y.retarget(to: frame.minY)
        width.retarget(to: frame.width)
        height.retarget(to: frame.height)
    }

    mutating func snap(to frame: Rect) {
        x.snap(to: frame.minX)
        y.snap(to: frame.minY)
        width.snap(to: frame.width)
        height.snap(to: frame.height)
    }

    mutating func advance(by dt: Double) {
        x.advance(by: dt)
        y.advance(by: dt)
        width.advance(by: dt)
        height.advance(by: dt)
    }

    func isSettled(epsilon: Double = 0.5, velocityEpsilon: Double = 0.5) -> Bool {
        x.isSettled(epsilon: epsilon, velocityEpsilon: velocityEpsilon)
            && y.isSettled(epsilon: epsilon, velocityEpsilon: velocityEpsilon)
            && width.isSettled(epsilon: epsilon, velocityEpsilon: velocityEpsilon)
            && height.isSettled(epsilon: epsilon, velocityEpsilon: velocityEpsilon)
    }
}
