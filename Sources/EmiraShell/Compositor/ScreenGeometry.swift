import AppKit
import EmiraCore

// Cocoa's global origin is the primary screen's bottom-left and AX's is its top-left, so the two
// differ by one reflection, its own inverse, which holds for every display with no special case.

/// Re-read on `Event.screensChanged`: a new primary or resolution moves the flip line.
public struct ScreenGeometry: Sendable, Equatable {

    /// The primary screen's height.
    public let flipHeight: Double

    public init(flipHeight: Double) {
        self.flipHeight = flipHeight
    }

    /// The primary is the screen at the Cocoa origin: AppKit documents the order of `screens` loosely.
    public static func current() -> ScreenGeometry {
        let screens = NSScreen.screens
        let primary = screens.first { $0.frame.origin == .zero } ?? screens.first
        return ScreenGeometry(flipHeight: Double(primary?.frame.maxY ?? 0))
    }

    public func cocoa(_ rect: Rect) -> CGRect {
        CGRect(x: rect.minX, y: flipHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    public func core(_ rect: CGRect) -> Rect {
        Rect(x: Double(rect.minX), y: flipHeight - Double(rect.maxY),
             width: Double(rect.width), height: Double(rect.height))
    }

    public func local(_ rect: Rect, in windowFrame: CGRect) -> CGRect {
        let global = cocoa(rect)
        return CGRect(x: global.minX - windowFrame.minX,
                      y: global.minY - windowFrame.minY,
                      width: global.width,
                      height: global.height)
    }

    /// No `flipHeight`: the reflection cancels between two rects measured from the same origin.
    public func local(_ rect: Rect, within parent: Rect) -> CGRect {
        CGRect(x: rect.minX - parent.minX,
               y: parent.maxY - rect.maxY,
               width: rect.width,
               height: rect.height)
    }

    public static func struts(of screen: NSScreen) -> EdgeInsets {
        struts(frame: screen.frame, visible: screen.visibleFrame)
    }

    static func struts(frame: CGRect, visible: CGRect) -> EdgeInsets {
        EdgeInsets(top: max(Double(frame.maxY - visible.maxY), 0),
                   left: max(Double(visible.minX - frame.minX), 0),
                   bottom: max(Double(visible.minY - frame.minY), 0),
                   right: max(Double(frame.maxX - visible.maxX), 0))
    }

    /// The one reader of a screen's number, since capture, the overlay and the core must agree on it.
    /// `index` stands in for a screen with none, so the core gets a distinct id and capture fails
    /// rather than film another screen.
    public static func displayId(of screen: NSScreen, at index: Int = 0) -> CGDirectDisplayID {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        return number ?? CGDirectDisplayID(index)
    }

    public static func monitorId(of screen: NSScreen, at index: Int = 0) -> MonitorId {
        MonitorId(UInt64(displayId(of: screen, at: index)))
    }

    public static func attached(_ screens: [NSScreen] = NSScreen.screens) -> Set<MonitorId> {
        Set(screens.enumerated().map { monitorId(of: $1, at: $0) })
    }

    /// In AppKit's order, which `Monitors` keeps. `isMain` is read here with the list: the window
    /// server changes the main display a beat before `NSScreen.screens` catches up.
    public func monitors(_ screens: [NSScreen]) -> [MonitorInfo] {
        let main = CGMainDisplayID()
        return screens.enumerated().map { index, screen in
            MonitorInfo(id: Self.monitorId(of: screen, at: index),
                        frame: core(screen.frame),
                        struts: Self.struts(of: screen),
                        isMain: Self.displayId(of: screen, at: index) == main,
                        name: screen.localizedName)
        }
    }
}
