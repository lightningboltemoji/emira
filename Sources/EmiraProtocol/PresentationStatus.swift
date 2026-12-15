import Foundation

// One whole snapshot per frame while a cover is up. An empty list is the window server being right again.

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

    public func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}
