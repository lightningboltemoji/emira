import Foundation

public enum Event: Sendable, Equatable, Codable {

    // Commands & the frame clock

    case command(Command)

    case tick(dt: Double)

    // Truth-plane observations (AX + `NSWorkspace`) — reality folded into `World`

    case windowCreated(WindowSnapshot)

    case windowDestroyed(WindowId)

    /// From outside. A drifted landing of our own is `placementCorrected` or `parkCorrected`, which
    /// know what was asked for.
    case windowFrameChanged(WindowId, Rect)

    case windowSelfPlaced(WindowId)

    /// `nil` when focus left every managed window.
    case focusChanged(WindowId?, origin: FocusOrigin)

    case windowMinimized(WindowId)

    case windowHidden(WindowId)

    /// Takes focus: the user restored it.
    case windowDeminimized(WindowId)

    /// Leaves focus to the app's own report of which window the user is in.
    case windowUnhidden(WindowId)

    /// A reading of each frame the shell learns, since macOS posts nothing for either edge.
    case windowFullScreen(WindowId, Bool)

    /// Read only for a window emira doesn't place.
    case windowShown(WindowId, Bool)

    /// No window: what matters is which one moves, and the core latches that (`Drag`).
    case dragBegan

    /// Disarms a press nothing moved under. A dragged window reports frames while the button is down,
    /// so a first movement after this is the app's own.
    case dragReleased

    /// Once the dragged window stops moving, which is later than the mouse-up.
    case dragEnded

    case pointerEntered(WindowId)

    case hoistClicked(WindowId)

    /// The managed windows in front of the float where they overlap it, front first.
    case stackRead(WindowId, over: [WindowId])

    case peekClicked(WindowId)

    /// Edge-triggered: which motion counts is the shell's filter.
    case pointerWoke

    /// Nothing has moved yet; opening the session is what starts the frame clock the drains ride on.
    case trackpadScrollBegan

    /// Normalized pad units since the last drain, `+x` to the pad's right: what a fraction of the pad
    /// means is the core's to say.
    case trackpadScrolled(by: Double)

    /// Normalized units per second, smoothed by the shell, which has the samples' timestamps.
    case trackpadScrollEnded(velocity: Double)

    /// No pid: the fact is that a hide issued from the background has been discarded.
    case appActivated

    case configChanged(Config)

    /// Every display, in system enumeration order.
    case screensChanged([MonitorInfo])

    // Effect feedback — every effect's result is just another event

    case axLanded(WindowId)

    case placementCorrected(WindowId, requested: Rect, actual: Rect)

    /// About the nub only: a park says nothing about size, so this never becomes a `SizeCorrection`.
    case parkCorrected(WindowId, requested: Rect, actual: Rect)

    /// Also a write that went through but couldn't be read back. Either way the frame written is a
    /// guess (`World.unverified`), and the next pass asks again.
    case axFailed(WindowId)

    /// The window's own still, or one kept from an earlier cover where `CoverMode.standsIn`.
    case captureReady(WindowId)

    /// The window's own still, after a stand-in. It settles nothing: the gates were paid at
    /// `captureReady`.
    case captureRefreshed(WindowId)

    /// With `coverOnScreen`, the teleport gate: the pass fires on whichever lands last. Sent on the
    /// shell's expiry regardless, since a fence is a delay, not a veto.
    case focusConfirmed(WindowId)

    /// Committing a frame isn't displaying one: until this arrives nothing hides the desktop. Sent
    /// once per raise.
    case coverOnScreen(MonitorId)

    /// Instead of the batch's `captureReady`s.
    case coverUnavailable(MonitorId)

    case crossfadeDone(MonitorId)

    /// One deadline per cover, since one hung app mustn't bound another display's wait.
    case holdTimeout(MonitorId)
}

public enum FocusOrigin: String, Sendable, Equatable, Codable, CaseIterable {
    /// Never refused: the reducer wrote this focus when it asked for it.
    case ours
    case system
}

public struct WindowSnapshot: Sendable, Equatable, Codable {
    public let id: WindowId
    public let bundleId: String
    /// At first sight; never used for identity.
    public let title: String
    public let role: WindowRole
    public let frame: Rect
    public let isMinimized: Bool
    public let wasAlreadyOpen: Bool

    public init(
        id: WindowId, bundleId: String, title: String, role: WindowRole,
        frame: Rect, isMinimized: Bool = false, wasAlreadyOpen: Bool = false
    ) {
        self.id = id
        self.bundleId = bundleId
        self.title = title
        self.role = role
        self.frame = frame
        self.isMinimized = isMinimized
        self.wasAlreadyOpen = wasAlreadyOpen
    }

    public func metAlreadyOpen() -> WindowSnapshot {
        WindowSnapshot(id: id, bundleId: bundleId, title: title, role: role,
                       frame: frame, isMinimized: isMinimized, wasAlreadyOpen: true)
    }
}

public enum WindowRole: String, Sendable, Codable, CaseIterable, Equatable {
    case standard
    case dialog
    case sheet
    case panel
    case popover
    case other

    public var tiles: Bool { self == .standard }
}

public struct MonitorInfo: Sendable, Equatable, Codable {
    public let id: MonitorId
    public let frame: Rect
    /// Menu bar and Dock, live, since the Dock moves between displays.
    public let struts: EdgeInsets
    /// Exactly one attached display is main.
    public let isMain: Bool
    /// What a `[[display]]` block matches and `emira watch` prints, so the one is always the other.
    public let name: String

    public init(id: MonitorId, frame: Rect, struts: EdgeInsets = .zero, isMain: Bool = false,
                name: String = "") {
        self.id = id
        self.frame = frame
        self.struts = struts
        self.isMain = isMain
        self.name = name
    }
}

