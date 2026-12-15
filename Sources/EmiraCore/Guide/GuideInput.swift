import Foundation

// Screen points on one display, live: the frames are what the compositor draws this frame, so a guide
// moves with the desktop rather than a frame behind it.

public struct GuideInput: Equatable, Sendable {

    public struct Window: Equatable, Sendable {
        public let id: WindowId
        public let bundleId: String

        public init(id: WindowId, bundleId: String) {
            self.id = id
            self.bundleId = bundleId
        }
    }

    /// Windows top to bottom.
    public struct Column: Equatable, Sendable {
        public let id: ColumnId
        public let windows: [Window]

        public init(id: ColumnId, windows: [Window]) {
            self.id = id
            self.windows = windows
        }
    }

    /// Also the viewport marker's rect: the strip is in screen space with the scroll applied.
    public let workingArea: Rect
    /// In drawing order: strip order, or a cascade's stacking order.
    public let columns: [Column]
    /// False for a cascade, whose tiles overlap and share no edges.
    public let divides: Bool
    /// Windows the shown strip doesn't place, such as a neighbouring workspace sliding through. They
    /// draw a tile and divide nothing.
    public let passing: [Window]
    public let frames: [WindowId: Rect]
    /// `nil` when this display doesn't hold focus.
    public let focus: WindowId?
    /// The focus ring's travel still to go, added to the focused window's frame.
    public let focusDisplacement: Rect

    public init(workingArea: Rect, columns: [Column], passing: [Window] = [],
                frames: [WindowId: Rect], focus: WindowId? = nil,
                focusDisplacement: Rect = .zero, divides: Bool = true) {
        self.workingArea = workingArea
        self.columns = columns
        self.divides = divides
        self.passing = passing
        self.frames = frames
        self.focus = focus
        self.focusDisplacement = focusDisplacement
    }

    public var strip: Rect {
        columns.lazy.flatMap(\.windows)
            .compactMap { frames[$0.id] }
            .reduce(Rect.zero) { $0.union($1) }
    }
}
