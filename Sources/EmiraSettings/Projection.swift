import AppKit
import EmiraCore

// Display-local: the display's origin is `(0, 0)` and the arrangement of monitors never enters, so no
// `flipHeight` is needed; the reflection cancels between two rects measured from the same origin.

public struct Projection: Sendable, Equatable {

    /// True points, top-left origin.
    public let displayFrame: Rect
    public let workingArea: Rect
    /// `mockWidth / displayFrame.width`.
    public let k: Double
    /// The part of the display the slab shows, in true points: the whole of it at rest. It zooms inside
    /// the monitor's clip, so the bezel never moves.
    public let camera: Rect

    public init(displayFrame: Rect, workingArea: Rect, k: Double, camera: Rect? = nil) {
        self.displayFrame = displayFrame
        self.workingArea = workingArea
        self.k = k
        self.camera = camera ?? displayFrame
    }

    public func looking(at camera: Rect) -> Projection {
        Projection(displayFrame: displayFrame, workingArea: workingArea, k: k, camera: camera)
    }

    /// True points to mock points. Everything downstream multiplies by this and never by `k`, so a
    /// push-in scales title bars, radii and shadows too.
    public var scale: Double {
        camera.width > 0 ? displayFrame.width * k / camera.width : k
    }

    /// `visibleFrame` inside `frame` is the working area the daemon lays out against.
    public init(screen: NSScreen, mockWidth: Double) {
        let frame = screen.frame
        let visible = screen.visibleFrame
        self.init(displayFrame: Rect(x: 0, y: 0,
                                     width: Double(frame.width), height: Double(frame.height)),
                  workingArea: Rect(x: Double(visible.minX - frame.minX),
                                    y: Double(frame.maxY - visible.maxY),
                                    width: Double(visible.width), height: Double(visible.height)),
                  k: mockWidth / Double(frame.width))
    }

    public var mockSize: CGSize {
        CGSize(width: displayFrame.width * k, height: displayFrame.height * k)
    }

    /// The camera width at which one real point is one mock point: the closest a camera may go.
    public var lifeSizeWidth: Double { displayFrame.width * k }

    public var menuBandHeight: Double {
        (workingArea.minY - displayFrame.minY) * scale
    }

    /// Into the slab's bottom-left layer space, reflected about the camera rather than the display.
    public func mock(_ rect: Rect) -> CGRect {
        let scale = self.scale
        return CGRect(x: (rect.minX - camera.minX) * scale,
                      y: (camera.maxY - rect.maxY) * scale,
                      width: rect.width * scale,
                      height: rect.height * scale)
    }

    public func mock(_ length: Double) -> CGFloat { length * scale }
}
