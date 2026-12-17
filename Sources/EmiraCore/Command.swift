import Foundation

public enum Direction: String, Sendable, Codable, CaseIterable, Equatable {
    case left, right, up, down

    public var opposite: Direction {
        switch self {
        case .left: return .right
        case .right: return .left
        case .up: return .down
        case .down: return .up
        }
    }

    public var axis: Axis {
        switch self {
        case .left, .right: return .horizontal
        case .up, .down: return .vertical
        }
    }
}

public enum Axis: String, Sendable, Codable, CaseIterable, Equatable {
    case horizontal, vertical
}

/// Two sides, not four: a pin is full height, so it takes width off the strip and never height.
public enum PinSide: String, Sendable, Codable, CaseIterable, Equatable {
    case left, right

    public var opposite: PinSide { self == .left ? .right : .left }

    public var towardsStrip: Direction { self == .left ? .right : .left }
}

/// Not a `PinSide` and a `Toggle`: there's no toggling without a side, and `off` names none.
public enum PinIntent: String, Sendable, Codable, CaseIterable, Equatable {
    case left
    case toggleLeft = "toggle-left"
    case right
    case toggleRight = "toggle-right"
    case off

    public var side: PinSide? {
        switch self {
        case .left, .toggleLeft: return .left
        case .right, .toggleRight: return .right
        case .off: return nil
        }
    }

    public var toggles: Bool { self == .toggleLeft || self == .toggleRight }
}

public enum Toggle: String, Sendable, Codable, CaseIterable, Equatable {
    case on, off, toggle

    public func resolved(current: Bool) -> Bool {
        switch self {
        case .on: return true
        case .off: return false
        case .toggle: return !current
        }
    }
}

/// Keys and values as the user spelled them: the schema that reads them is `EmiraConfig`'s, and the
/// core only passes them through.
public enum OverrideIntent: Sendable, Codable, Equatable {
    case set(key: String, value: String)
    /// Lays `value` over `key`, unless it's already laid there: then lifts it.
    case toggle(key: String, value: String)
    /// `nil` lifts every override.
    case reset(key: String?)
}

/// A magnitude: the verb carries the sign, so `grow -10%` is an error rather than a second spelling
/// of `shrink 10%`.
public enum SizeDelta: Sendable, Codable, Equatable {
    /// Points, not device pixels, though `px` is accepted as a spelling.
    case points(Double)
    case percent(Double)

    public func resolved(available: Double) -> Double {
        switch self {
        case .points(let points): return points
        case .percent(let percent): return available * percent / 100
        }
    }
}

/// A relative reference clamps at the ends, never wraps.
public enum WorkspaceRef: Sendable, Codable, Equatable {
    case name(WorkspaceName)
    case next
    case previous
    case nextOccupied
    case previousOccupied
}

/// One with nowhere to go resolves to the acting display, which every verb reads as a no-op.
public enum MonitorRef: Sendable, Codable, Equatable {
    /// 1-based, in system enumeration order.
    case index(Int)
    case direction(Direction)
    case next
    case previous
    case nextWrapping
    case previousWrapping
}

public enum Command: Sendable, Codable, Equatable {
    case focus(Direction)
    case moveWindow(Direction)
    case moveToWorkspace(WorkspaceRef)
    case moveToWorkspaceAndFocus(WorkspaceRef)
    case cycleWidth
    case grow(SizeDelta)
    case shrink(SizeDelta)
    case cycleHeight
    case consumeOrExpel(Direction)
    /// The column at the strip's full width; not macOS's native full screen.
    case fullscreen(Toggle)
    case setLayout(Layout.Kind)
    case float(Toggle)
    case pin(PinIntent)
    /// Between this display's pins and the strip, either way.
    case focusPinned
    case focusWorkspace(WorkspaceRef)
    case focusMonitor(MonitorRef)
    case moveToMonitor(MonitorRef)
    case moveToMonitorAndFocus(MonitorRef)
    case moveWorkspaceToMonitor(MonitorRef)
    case moveWorkspaceToMonitorAndFocus(MonitorRef)
    case closeWindow
    case centerColumn
    /// Opens over the acting display's strip, closes it if it's open there, and moves it if it's open
    /// on another display.
    case toggleDrawer(String)
    /// `toggleDrawer` without the close.
    case openDrawer(String)
    /// Whichever is open on the acting display.
    case closeDrawer
    /// Evicts the occupant: the user named this window, as `pin` names a side.
    case moveIntoDrawer(String)
    /// Onto the strip in view, keeping focus.
    case moveOutOfDrawer
    /// `moveOutOfDrawer` if the focused window is this drawer's, otherwise `moveIntoDrawer`.
    case toggleInDrawer(String)
    /// Through `/bin/sh`, without waiting. A window it opens arrives later as an ordinary creation.
    case exec(String)
    /// What it changes arrives as `configChanged`.
    case override(OverrideIntent)
    case debug(DebugCommand)
    case watch(WatchStream)
}

public enum WatchStream: String, Sendable, Codable, Equatable, CaseIterable {
    case desktop
    case presentation
}

public enum DebugCommand: Sendable, Codable, Equatable {
    case state
    /// As launch places a window a rule sends elsewhere: no cover, no switch, and focus kept unless
    /// the window holding it leaves the strip in view.
    case move(WindowSelector, to: DebugDestination)
}

public enum DebugDestination: Sendable, Codable, Equatable {
    case workspace(WorkspaceName)
    /// Filled closed, as a rule fills it at launch.
    case drawer(String)
}

public enum WindowSelector: Sendable, Codable, Equatable {
    case id(WindowId)
    /// A bundle identifier, or an executable's path.
    case app(String)
}
