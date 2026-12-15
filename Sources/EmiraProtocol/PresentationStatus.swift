import Foundation

// What `emira watch presentation` streams: every window a cover is drawing, and where — which during a
// transition is not where the window server has it, since the reals have already teleported behind it.
//
// **Spelled in the window server's own terms**, so a reader needs to know nothing about emira: a window
// is its `kCGWindowNumber`, its bounds are `kCGWindowBounds` (global points from the top left of the
// main display, `CGRect(dictionaryRepresentation:)` reads them back), and how much of it shows is
// `kCGWindowAlpha`'s sense of alpha. A window this lists stands where it says; one it does not is where
// the window server says. An empty list is the window server being right again.
//
// **One line per frame while a cover is up**, each a whole snapshot, so a reader that falls behind can
// drop every line but the newest — which is what the socket does for it. Silent at rest.

/// One snapshot of the presentation plane, as `watch presentation` publishes it.
public struct PresentationStatus: Sendable, Equatable, Codable {

    /// Bumped when a field changes meaning or goes away; a field added is not a bump.
    public static let currentVersion = 1

    /// A rectangle as `CGRectCreateDictionaryRepresentation` writes one.
    public struct Bounds: Sendable, Equatable, Codable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        enum CodingKeys: String, CodingKey {
            case x = "X", y = "Y", width = "Width", height = "Height"
        }
    }

    /// One window as a cover draws it this frame.
    public struct Window: Sendable, Equatable, Codable {
        /// The window server's number for it.
        public var number: UInt32
        /// Where it is drawn: after every displacement and every scale the cover applies.
        public var bounds: Bounds
        /// How much of it is drawn, `0…1`. `0` is a window the cover shows nowhere — dissolved, or with
        /// nothing to draw it from — while the real one stands somewhere behind the cover.
        public var alpha: Double
        /// Whether it is drawn as the key window, which macOS gives a deeper shadow than the rest.
        public var focused: Bool
        /// The rounding of its corners, in points, as read off its pixels.
        public var cornerRadius: Double

        public init(number: UInt32, bounds: Bounds, alpha: Double, focused: Bool, cornerRadius: Double) {
            self.number = number
            self.bounds = bounds
            self.alpha = alpha
            self.focused = focused
            self.cornerRadius = cornerRadius
        }
    }

    public var version: Int
    /// Bottom to top, each cover's in its own stacking order. A window crossing displays is drawn by
    /// both covers and listed once for each.
    public var windows: [Window]

    public init(windows: [Window], version: Int = PresentationStatus.currentVersion) {
        self.version = version
        self.windows = windows
    }

    /// The snapshot as one compact line of JSON, keys sorted — what `watch presentation` prints.
    public func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}
