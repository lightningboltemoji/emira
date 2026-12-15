import Foundation

// The command vocabulary — the one list of "things you can ask emira to do", reused by every surface
// (CLI, hotkeys, config bindings, the wire protocol) so a new verb is added in exactly one place.

/// The four cardinal directions on the strip. Left/right run along the ribbon (between columns);
/// up/down run within a column (between the windows stacked in it).
public enum Direction: String, Sendable, Codable, CaseIterable, Equatable {
    case left, right, up, down

    /// The reversed direction.
    public var opposite: Direction {
        switch self {
        case .left: return .right
        case .right: return .left
        case .up: return .down
        case .down: return .up
        }
    }

    /// Which axis this direction travels.
    public var axis: Axis {
        switch self {
        case .left, .right: return .horizontal
        case .up, .down: return .vertical
        }
    }
}

/// The two axes: horizontal is the infinite ribbon of columns, vertical the stack inside one column.
public enum Axis: String, Sendable, Codable, CaseIterable, Equatable {
    case horizontal, vertical
}

/// Which edge of a display a window is pinned to. Two sides rather than four: a pin is full height,
/// so it takes width off the strip and never height, and the strip's own axis is horizontal.
public enum PinSide: String, Sendable, Codable, CaseIterable, Equatable {
    case left, right

    /// The other side.
    public var opposite: PinSide { self == .left ? .right : .left }

    /// Which way the strip lies from this pin — what `focus` travels along to leave it.
    public var towardsStrip: Direction { self == .left ? .right : .left }
}

/// What `pin` does with the focused window. Five cases rather than a `PinSide` and a `Toggle`, because
/// the two are not independent: there is no toggling without a side to toggle against, and `off` names
/// no side at all.
public enum PinIntent: String, Sendable, Codable, CaseIterable, Equatable {
    case left
    case toggleLeft = "toggle-left"
    case right
    case toggleRight = "toggle-right"
    case off

    /// The edge this intent names, or `nil` for `off`.
    public var side: PinSide? {
        switch self {
        case .left, .toggleLeft: return .left
        case .right, .toggleRight: return .right
        case .off: return nil
        }
    }

    /// Whether a window already pinned to `side` comes off instead.
    public var toggles: Bool { self == .toggleLeft || self == .toggleRight }
}

/// A boolean command: forced on/off, or flipped. `.on`/`.off` let a script assert an absolute state
/// without knowing the current one.
public enum Toggle: String, Sendable, Codable, CaseIterable, Equatable {
    case on, off, toggle

    /// Resolve against the present state.
    public func resolved(current: Bool) -> Bool {
        switch self {
        case .on: return true
        case .off: return false
        case .toggle: return !current
        }
    }
}

/// What `override` asks of the in-memory layer over the config file. Keys and values are carried as the
/// user spelled them — the way `emira config set` takes them — because the schema that reads them is
/// `EmiraConfig`'s, and the core only passes them through.
public enum OverrideIntent: Sendable, Codable, Equatable {
    /// Lay `value` over the file's `key`, replacing whatever override that key already had.
    case set(key: String, value: String)
    /// The same, unless `key` is already laid at `value` — then lift it, back to the file.
    case toggle(key: String, value: String)
    /// Lift `key`'s override, or every override when `nil`.
    case reset(key: String?)
}

/// How much to change a size by — the argument to `grow` / `shrink`. Always a magnitude: the verb
/// carries the sign, so `grow -10%` is a syntax error rather than a second spelling of `shrink 10%`.
/// A percentage is of the monitor's working extent, not of the current size, so the steps are uniform,
/// the two verbs are exact inverses, and it composes with the presets.
public enum SizeDelta: Sendable, Codable, Equatable {
    /// Points, not device pixels. `px` is accepted as a spelling because it is what people type.
    case points(Double)
    /// A percentage of the working extent (`grow 10%` of an 1800 pt-wide area is 180 pt).
    case percent(Double)

    /// This delta in points, against the working extent a percentage measures.
    public func resolved(available: Double) -> Double {
        switch self {
        case .points(let points): return points
        case .percent(let percent): return available * percent / 100
        }
    }
}

/// A user-facing way to name one of the 36 workspace addresses — by the character that spells it, or
/// relative to the focused one. A *reference*, not a `WorkspaceName`: a relative ref has no name until
/// `Workspaces.resolve(_:)` resolves it against focus and occupancy. Relative refs clamp, never wrap.
public enum WorkspaceRef: Sendable, Codable, Equatable {
    /// The address spelled by its character — `1`…`9`, `0`, then `a`…`z`.
    case name(WorkspaceName)
    /// The next address along, occupied or not.
    case next
    /// The previous address, occupied or not.
    case previous
    /// The next address holding a window.
    case nextOccupied
    /// The previous address holding a window.
    case previousOccupied
}

/// A user-facing way to name one of the attached displays — by its place in the enumeration, by where
/// it sits relative to the one the user is on, or by stepping along the enumeration. A *reference*, not
/// a `MonitorId`: nothing here names a display until `State.resolve(_:)` resolves it against the
/// attached set and their geometry. Clamps rather than wrapping, exactly as `WorkspaceRef` does — a ref
/// with nowhere to go resolves to the acting monitor, which every verb reads as the no-op it is.
public enum MonitorRef: Sendable, Codable, Equatable {
    /// The `n`-th display, 1-based, in system enumeration order.
    case index(Int)
    /// The display spatially nearest in a direction. Nothing that way is a no-op: the desktop has an
    /// edge, where the strip does not.
    case direction(Direction)
    /// The next display in enumeration order.
    case next
    /// The previous display in enumeration order.
    case previous
}

/// The complete set of operations emira can perform. The `Codable` shape is Swift's synthesized enum
/// form (`{"focus":{"_0":"left"}}`); `EmiraProtocol` owns the outer envelope.
public enum Command: Sendable, Codable, Equatable {
    /// Move keyboard focus to the neighbouring column (left/right) or window-in-column (up/down).
    case focus(Direction)
    /// Move the focused window one slot in the given direction.
    case moveWindow(Direction)
    /// Move the focused window to another workspace, leaving focus behind on this one.
    case moveToWorkspace(WorkspaceRef)
    /// Move the focused window to another workspace and follow it there.
    case moveToWorkspaceAndFocus(WorkspaceRef)
    /// Cycle the focused column through the preset widths.
    case cycleWidth
    /// Widen the focused column by a delta — the continuous alternative to `cycleWidth`'s ladder,
    /// bounded above by the working width.
    case grow(SizeDelta)
    /// Narrow the focused column by a delta, bounded below by a floor and by what the app accepts.
    case shrink(SizeDelta)
    /// Cycle the focused window through the preset heights (within its column).
    case cycleHeight
    /// Pull the adjacent window *into* this column, or push the focused one *out* — direction selects.
    case consumeOrExpel(Direction)
    /// Toggle (or force) the focused *column* to the strip's full width. Not macOS's native full screen
    /// (no new Space) — neighbours just scroll out of view, and toggling off restores the exact width.
    case fullscreen(Toggle)
    /// Put the focused workspace into a layout. Per workspace, seeded from `layout.default`, and not
    /// remembered across a restart.
    case setLayout(Layout.Kind)
    /// Toggle (or force) floating (untiled) for the focused window.
    case float(Toggle)
    /// Hold the focused window at an edge of the acting display, where every workspace can see it —
    /// or let it go. A pinned window is on no strip: it takes width off the strip and gives it back,
    /// and the workspace underneath scrolls past it.
    case pin(PinIntent)
    /// Move focus between what this display holds pinned and the strip, and back.
    case focusPinned
    /// Show a workspace and focus it, wherever it lives — focus follows to the display holding it.
    case focusWorkspace(WorkspaceRef)
    /// Move the user to another display, whatever that display is showing.
    case focusMonitor(MonitorRef)
    /// Move the focused window to the workspace another display is *showing*, leaving focus behind.
    case moveToMonitor(MonitorRef)
    /// Move the focused window to the workspace another display is showing and follow it there.
    case moveToMonitorAndFocus(MonitorRef)
    /// Hand the focused workspace to another display, which shows it; this one falls back to another
    /// of its own. The one verb whose subject is the focused *monitor* rather than the focused window.
    case moveWorkspaceToMonitor(MonitorRef)
    /// …and follow it to that display.
    case moveWorkspaceToMonitorAndFocus(MonitorRef)
    /// Close the focused window.
    case closeWindow
    /// Scroll the strip so the focused column is centred in the viewport.
    case centerColumn
    /// Run a command line through `/bin/sh`, without waiting for it. emira takes a bound chord from
    /// every app on the machine, so it has to be able to hand one back — launching a terminal is the
    /// keystroke a window manager most owes its user. Says nothing about the desktop: a window the
    /// process opens arrives later as an ordinary creation.
    case exec(String)
    /// Change a setting in memory, over what the config file says, until it is reset or the daemon
    /// restarts. Says nothing about the desktop: what changes it arrives as `configChanged`.
    case override(OverrideIntent)
    /// Look inside emira, or arrange it for a test — the commands behind `emira debug`, which are not the
    /// vocabulary: none can be bound to a key, and any may change between releases.
    case debug(DebugCommand)
    /// Stream JSON lines, a snapshot now and another whenever it changes. A read, like `debug state`,
    /// but the connection stays open. Which stream is `WatchStream`'s to say.
    case watch(WatchStream)
}

/// What a `watch` streams. Two, because they change at two rates and a reader wants one or the other:
/// the desktop's facts change a few times a command, and the presentation plane changes every frame.
public enum WatchStream: String, Sendable, Codable, Equatable, CaseIterable {
    /// Where you are: what each display shows, its columns and where focus is — for a bar or a script.
    case desktop
    /// Where windows are *drawn* while a cover stands in for them, which is not where the window server
    /// has them. For anything that draws beside windows and would otherwise trust the window server's
    /// list mid-transition: a shadow, a border.
    case presentation
}

/// What `emira debug` can ask of the daemon. One enum, so that what is *not* the vocabulary is answered
/// in one place: `Command.parse` refuses all of it, and only the CLI can send it.
public enum DebugCommand: Sendable, Codable, Equatable {
    /// Dump the live `State` as JSON over the socket.
    case state
    /// Put windows on a workspace at once, as launch places one a rule sends elsewhere: no cover, no
    /// switch, and focus kept unless the window holding it leaves the strip in view.
    case move(WindowSelector, to: WorkspaceName)
}

/// Which windows a debug command acts on.
public enum WindowSelector: Sendable, Codable, Equatable {
    /// One window, by the id the state dump prints.
    case id(WindowId)
    /// Every window of one app, by its `bundleId` — a bundle identifier, or an executable's path.
    case app(String)
}
