import CoreGraphics
import EmiraCore
import Foundation

@MainActor
public protocol CursorSurface: AnyObject {
    var canHideCursor: Bool { get }

    /// One increment of the window server's count; the executor does the balancing.
    func hideCursor()

    /// Show it again, once.
    func showCursor()

    /// Where the pointer is, in top-left global coordinates — the core's own space.
    var location: Point { get }

    /// Put the pointer at `point`, in the same space. Posts no event.
    func warp(to point: Point)
}

/// Executes `Effect.setCursorHidden` against the real cursor.
@MainActor
public final class PointerExecutor: Executor {

    private let surface: any CursorSurface

    /// An upper bound on the window server's count, which an activation resets without telling us: too
    /// many shows floor at zero, and too few leave a desktop with no cursor.
    private var hideDepth = 0

    public var isCursorHidden: Bool { hideDepth > 0 }

    public var onCursorHidden: (@MainActor (Bool) -> Void)?

    /// Centre a pointer already inside the rect too: `[pointer] follows-focus`'s upper two rungs.
    public var recentres = false

    /// A warp posts no event, so this is the only way the sample readers hear of it.
    public var onWarp: (@MainActor (Point) -> Void)?

    public init(surface: any CursorSurface) {
        self.surface = surface
    }

    public var canHideCursor: Bool { surface.canHideCursor }

    public func execute(_ effects: [Effect], feedback: EventSink) {
        for effect in effects {
            switch effect {
            case .setCursorHidden(let hidden):
                setCursorHidden(hidden)

            case .warpPointer(let rect):
                warp(into: rect)

            // Other planes': `CompositingExecutor` routes them elsewhere.
            case .setFrame, .park, .capture, .keepStills, .setHoists, .setPeeks, .setScrims, .setTarp,
                 .setDesktopShown,
                 .setCoverClearing, .confirmFocus, .beginTransition,
                 .extendCover,
                 .elevateLayer, .setLayerFrame, .setLayerOpacity, .setCoverScale, .hideLayer, .refreshLayer,
                 .endTransition, .focus,
                 .restoreFocus, .focusNothing, .raise, .closeWindow, .exec, .override:
                break
            }
        }
    }

    public func restoreCursor() {
        setCursorHidden(false)
    }

    /// Here rather than in the core, because only the shell can read where the pointer is now.
    private func warp(into rect: Rect) {
        guard recentres || !rect.contains(surface.location) else { return }
        surface.warp(to: rect.center)
        onWarp?(rect.center)
    }

    /// Every hide is executed, but the notification stays an edge: arming the wake again would re-anchor
    /// it.
    private func setCursorHidden(_ hidden: Bool) {
        let wasHidden = isCursorHidden
        if hidden {
            surface.hideCursor()
            hideDepth += 1
        } else {
            // A show with nothing outstanding does not reach the cursor: the count is shared with every
            // other process on this connection's display, and paying out a hide we did not make is the
            // one failure here that outlives the process.
            guard wasHidden else { return }
            for _ in 0..<hideDepth { surface.showCursor() }
            hideDepth = 0
        }
        guard hidden != wasHidden else { return }
        onCursorHidden?(hidden)
    }
}

@MainActor
public final class SystemCursor: CursorSurface {

    public init() {}

    public var canHideCursor: Bool { CursorConnection.isAvailable }

    /// The `display` argument is ignored and the count belongs to the connection, so one call hides it
    /// everywhere.
    public func hideCursor() {
        guard CursorConnection.markConnection() else { return }
        CGDisplayHideCursor(CGMainDisplayID())
    }

    public func showCursor() {
        CGDisplayShowCursor(CGMainDisplayID())
    }

    /// `CGEvent` and `CGWarpMouseCursorPosition` both speak the core's top-left space, so nothing flips
    /// here.
    public var location: Point {
        guard let event = CGEvent(source: nil) else { return .zero }
        return Point(x: Double(event.location.x), y: Double(event.location.y))
    }

    /// The re-association isn't optional: a warp starts an interval in which the window server ignores
    /// real mouse deltas, so the user's next movement would be swallowed.
    public func warp(to point: Point) {
        CGWarpMouseCursorPosition(CGPoint(x: point.x, y: point.y))
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}
