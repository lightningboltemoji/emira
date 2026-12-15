import EmiraCore
import Foundation

/// Every case is a fact, never an instruction: `windowAppeared` says an app made a window, not "scan".
public enum WorldObservation: Sendable, Equatable {

    /// A `.regular` app, often before its windows exist and before it can be observed.
    case appLaunched(ScanTarget)

    case appTerminated(pid_t)

    /// `activationPolicy` became `.prohibited`, the first published sign of a quit. A fast app reaches
    /// `appTerminated` without it.
    case appDeparting(pid_t)

    /// ⌘H. The windows still exist and come back where they were.
    case appHidden(pid_t)

    case appUnhidden(pid_t)

    case windowAppeared(pid_t)

    case windowVanished(WindowId)

    /// Moved or resized.
    case windowMoved(WindowId)

    case windowMinimized(WindowId)

    case windowDeminimized(WindowId)

    case focusMoved(WindowId)

    /// Focus on something of the app's that emira doesn't manage: a window it declined, one not bound
    /// yet, or a sheet. The element names the window once a scan binds it.
    case focusMovedUnmanaged(pid_t, element: AXWindow? = nil)

    /// A possible focus change, and the only report of one from an app that posts no `focusMoved`.
    case windowBecameMain(WindowId)

    /// Anywhere on the system: what tells a window the user is dragging from one an app moved itself.
    /// Carries no window, since what matters is which window moves.
    case mouseDown

    /// The end of the press, not yet of the drag: the app goes on resizing for some milliseconds after.
    case mouseUp

    case pointerMoved(Point)

    /// `NSWorkspace` names the app, not the window.
    case appActivated(pid_t)
}

public enum FocusedWindowRead: Sendable, Equatable {
    /// Evidence of nothing, never to be read as `nil`.
    case unanswered
    /// Answered without naming a window: nothing has focus, or the app is gone or without AX.
    case unreadable
    /// A managed window, or the one a focused sheet is attached to, else `nil`.
    case window(WindowId?)
}

public enum FrameRead: Sendable, Equatable {
    case frame(Rect)
    case gone
    case unanswered
}

/// No decisions in any of it, so a test double answers the whole protocol from arrays.
@MainActor
public protocol ObservationSource: AnyObject {

    /// Called once.
    func start(_ deliver: @escaping @MainActor (WorldObservation) -> Void)

    /// An app still starting fails this with `.cannotComplete`, and ignoring that goes blind to its
    /// windows for good; the retry is the caller's.
    func watch(app: ScanTarget, then: @escaping @MainActor (Bool) -> Void)

    /// Idempotent.
    func watch(windows: [WindowId], of app: pid_t)

    func unwatch(window: WindowId, of app: pid_t)

    /// Releases the app's AX lane too, so only once it has quit.
    func unwatch(app: pid_t)

    func readFrame(of window: WindowId, then: @escaping @MainActor (FrameRead) -> Void)

    /// An app that loses its key window posts `AXFocusedWindowChanged` for a new one before the old
    /// element is destroyed, so only a read tells the user moving focus from macOS backfilling a dead
    /// window. `false` for a window the registry has forgotten, `nil` where the app didn't answer.
    func isAlive(_ window: WindowId, then: @escaping @MainActor (Bool?) -> Void)

    /// Answers exactly once.
    func focusedWindow(of app: pid_t, then: @escaping @MainActor (FocusedWindowRead) -> Void)

    /// `nil` when the app didn't answer.
    func isFullScreen(_ window: WindowId, then: @escaping @MainActor (Bool?) -> Void)
}

public extension ObservationSource {
    func isFullScreen(_ window: WindowId, then: @escaping @MainActor (Bool?) -> Void) { then(nil) }
}
