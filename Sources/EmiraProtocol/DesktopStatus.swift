import Foundation
import EmiraCore

// Every key is always present: an absent fact is `null`, never a missing key, or a consumer that merges
// each line into what it had would keep the focus that went away.

/// Each line is a whole snapshot, never a delta.
public struct DesktopStatus: Sendable, Equatable, Codable {

    /// Bumped when a field changes meaning or goes away, not when one is added.
    public static let currentVersion = 1

    public struct Window: Sendable, Equatable, Codable {
        public var id: WindowId
        /// The app's own name, localized: "Safari", not the bundle id.
        public var app: String
        public var bundle: String
        public var focused: Bool

        public init(id: WindowId, app: String, bundle: String, focused: Bool) {
            self.id = id
            self.app = app
            self.bundle = bundle
            self.focused = focused
        }
    }

    /// One column of a shown workspace, and its stack top to bottom.
    public struct Column: Sendable, Equatable, Codable {
        public var id: ColumnId
        public var focused: Bool
        /// What the names guide calls the column: the app of its largest window.
        public var app: String
        public var windows: [Window]

        public init(id: ColumnId, focused: Bool, app: String, windows: [Window]) {
            self.id = id
            self.focused = focused
            self.app = app
            self.windows = windows
        }
    }

    /// A window held at an edge of a display, on no workspace at all.
    public struct Pin: Sendable, Equatable, Codable {
        public var side: PinSide
        public var window: Window

        public init(side: PinSide, window: Window) {
            self.side = side
            self.window = window
        }
    }

    public struct Display: Sendable, Equatable, Codable {
        /// Opaque and stable while the display stays attached; a workspace's `display` names it.
        public var id: String
        /// What macOS calls the screen — "Built-in Retina Display".
        public var name: String
        /// Whether it holds the menu bar.
        public var main: Bool
        /// Whether it is the display verbs act on. Exactly one is, whenever any display is attached.
        public var focused: Bool
        public var workspace: WorkspaceName
        public var layout: Layout.Kind
        /// The shown workspace's columns, in strip order — a cascade's in slot order.
        public var columns: [Column]
        /// Left before right.
        public var pins: [Pin]

        public init(id: String, name: String, main: Bool, focused: Bool, workspace: WorkspaceName,
                    layout: Layout.Kind, columns: [Column], pins: [Pin]) {
            self.id = id
            self.name = name
            self.main = main
            self.focused = focused
            self.workspace = workspace
            self.layout = layout
            self.columns = columns
            self.pins = pins
        }
    }

    public struct Workspace: Sendable, Equatable, Codable {
        public var name: WorkspaceName
        /// The display holding it, or `nil` while no display is attached.
        public var display: String?
        public var shown: Bool
        public var windows: Int

        public init(name: WorkspaceName, display: String?, shown: Bool, windows: Int) {
            self.name = name
            self.display = display
            self.shown = shown
            self.windows = windows
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .name)
            try container.encode(display, forKey: .display)
            try container.encode(shown, forKey: .shown)
            try container.encode(windows, forKey: .windows)
        }
    }

    /// The focused window, wherever it is — a column, a pin, a drawer, or floating.
    public struct Focus: Sendable, Equatable, Codable {
        /// The display it is on, or `nil` when none can be named.
        public var display: String?
        /// The workspace holding it, or `nil` for a pinned window, which is on none.
        public var workspace: WorkspaceName?
        public var window: WindowId
        public var app: String
        public var bundle: String

        public init(display: String?, workspace: WorkspaceName?, window: WindowId, app: String,
                    bundle: String) {
            self.display = display
            self.workspace = workspace
            self.window = window
            self.app = app
            self.bundle = bundle
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(display, forKey: .display)
            try container.encode(workspace, forKey: .workspace)
            try container.encode(window, forKey: .window)
            try container.encode(app, forKey: .app)
            try container.encode(bundle, forKey: .bundle)
        }
    }

    /// A named window held off every workspace, and the display it's open on, if it is.
    public struct Drawer: Sendable, Equatable, Codable {
        public var name: String
        public var window: Window
        /// `nil` while closed.
        public var display: String?

        public init(name: String, window: Window, display: String?) {
            self.name = name
            self.window = window
            self.display = display
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .name)
            try container.encode(window, forKey: .window)
            try container.encode(display, forKey: .display)
        }
    }

    public var version: Int
    /// Whether anything is still in flight — a transition, the focus ring, a hand on the trackpad. A
    /// consumer that shows the desktop for a while after it changes counts from this going false.
    public var moving: Bool
    public var focus: Focus?
    /// In the order macOS enumerates them.
    public var displays: [Display]
    /// Occupied or shown, in address order: `1`–`9`, `0`, then `a`–`z`.
    public var workspaces: [Workspace]
    /// Every drawer holding a window, by name; an empty drawer isn't one.
    public var drawers: [Drawer]

    public init(moving: Bool, focus: Focus?, displays: [Display], workspaces: [Workspace],
                drawers: [Drawer] = [], version: Int = DesktopStatus.currentVersion) {
        self.version = version
        self.moving = moving
        self.focus = focus
        self.displays = displays
        self.workspaces = workspaces
        self.drawers = drawers
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(moving, forKey: .moving)
        try container.encode(focus, forKey: .focus)
        try container.encode(displays, forKey: .displays)
        try container.encode(workspaces, forKey: .workspaces)
        try container.encode(drawers, forKey: .drawers)
    }

    public func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}
