import ApplicationServices
import EmiraCore
import Foundation

// The Accessibility API in the only shape the rest of emira sees it: two value types over an
// `AXUIElement`, typed reads, no `CFTypeRef` in any signature. Three things a reader must not undo:
//
//  · Reads are window-level only. Nothing descends *below* a window — walking a Chromium/Electron or JVM
//    app's AX tree spins up its heavyweight accessibility engine and slows the whole machine. Naming the
//    application element's own children is not that walk, and `windows()` falls back to it.
//  · No coordinate flip here. `AXPosition` is global top-left from the primary display's top-left,
//    which is exactly `EmiraCore`'s virtual-strip space. The one flip lives in `ScreenGeometry`.
//  · `@unchecked Sendable` is sound: `AXUIElement` is an immutable CF handle and the AX client API is
//    callable from any thread. Swift cannot see that through a C type.

// Literals rather than the `kAX…` constants: the SDK exports some as Swift `String`s and omits others
// entirely (`AXFullScreen` has none).
private enum AXKey {
    static let windows = "AXWindows"
    /// The application element's own children: its windows, plus a menu bar the classifier drops.
    /// `windows()`'s second question, never a descent below a window.
    static let children = "AXChildren"
    static let title = "AXTitle"
    static let role = "AXRole"
    static let subrole = "AXSubrole"
    static let position = "AXPosition"
    static let size = "AXSize"
    static let minimized = "AXMinimized"
    /// Set on a window that has taken a native macOS full-screen Space of its own.
    static let fullScreen = "AXFullScreen"
    /// The window an app considers its main one. Half of "make this window key", and — as a settability
    /// rather than a value — the classifier's test for whether a window can be a primary one at all.
    static let main = "AXMain"
    /// The window that holds keyboard focus within its app. The other half.
    static let focused = "AXFocused"
    /// AppKit's assistive-client mode. See `EnhancedUI.swift`.
    static let enhancedUserInterface = "AXEnhancedUserInterface"
    /// An app's currently focused window. Read on activation, when `NSWorkspace` says an app came
    /// forward but not which of its windows.
    static let focusedWindow = "AXFocusedWindow"
    /// Whether the app is the active one. Written when AppKit's own activation is refused — see
    /// `AXWindowWriter.focus`.
    static let frontmost = "AXFrontmost"
    /// What an element hangs from: the window, for a sheet; the application, for a window. Read upward,
    /// so it is not the descent the file header rules out.
    static let parent = "AXParent"
    /// The window's own close button, and the only public way to close a foreign window. Like the title
    /// bar's parts below, a window-level *attribute* naming a standard part — not the child walk §7 rules
    /// out. A window that cannot be closed simply doesn't answer.
    static let closeButton = "AXCloseButton"
    static let minimizeButton = "AXMinimizeButton"
    static let zoomButton = "AXZoomButton"
    /// Present only on a window that can be the main window of a full-screen Space.
    static let fullScreenButton = "AXFullScreenButton"
    /// The title bar's text. Present exactly when a title bar shows its title — which is what answers
    /// for a titled window with no buttons, since AX lists only the buttons the style mask asked for.
    static let titleUIElement = "AXTitleUIElement"
}

/// An app that did not answer in time, which says nothing about what was asked of it. Thrown by the reads
/// that decide something, so a window's silence is never taken for what the window is.
struct AXUnanswered: Error {}

/// The AX *actions* emira performs. Separate from attributes because an action is performed, not
/// written, and confusing the two is a silent no-op.
private enum AXAction {
    /// Front of the app's window stack. Z-order only — it does not move keyboard focus.
    static let raise = "AXRaise"
    /// Click a button. Performed on a close button, never on a window.
    static let press = "AXPress"
}

/// An application's AX element. Created from a pid — the only place a pid appears above the shell's
/// boundary; the core keys apps by `bundleId`.
public struct AXApplication: @unchecked Sendable {

    public let pid: pid_t

    /// `internal` so nothing outside `EmiraShell` ever sees an `AXUIElement`.
    let element: AXUIElement

    /// `AXUIElementCreateApplication` performs no IPC, so this is safe on the main actor; every *read*
    /// through it is not.
    public init(pid: pid_t) {
        self.pid = pid
        self.element = AXUIElementCreateApplication(pid)
    }

    /// The attribute behind the `setFrame`-comes-out-wrong bug. Unreadable (most apps never expose it)
    /// collapses to `false`, i.e. "nothing to suspend".
    var isEnhancedUserInterfaceOn: Bool {
        copyAttribute(element, AXKey.enhancedUserInterface) as? Bool ?? false
    }

    /// Only called by `withEnhancedUserInterfaceSuspended`, and only on an app already answering the
    /// read — we never *introduce* the mode to an app without it.
    @discardableResult
    func setEnhancedUserInterface(_ on: Bool) -> Bool {
        setAttribute(element, AXKey.enhancedUserInterface, on as CFTypeRef)
    }

    /// The app's windows, window-level only. `[]` for anything not answering — no grant, no AX support,
    /// exited process, timeout — all of which mean "contributes no windows right now".
    ///
    /// An *empty* answer is asked again as `AXChildren`, which still lists the windows of an app that has
    /// stopped listing `AXWindows`. A *failed* read is not: that is usually the messaging timeout, and a
    /// second one would double what a hung app costs its lane.
    public func windows() -> [AXWindow] {
        guard let listed = copyAttribute(element, AXKey.windows) as? [AXUIElement] else { return [] }
        guard listed.isEmpty else { return listed.map(AXWindow.init) }
        let children = copyAttribute(element, AXKey.children) as? [AXUIElement] ?? []
        return children.map(AXWindow.init)
    }

    /// Bring the app forward through AX rather than AppKit. Answers the one refusal `activate()` has no
    /// way around (`AXWindowWriter.focus`); `false` from an app that does not expose the attribute.
    func makeFrontmost() -> Bool {
        setAttribute(element, AXKey.frontmost, true as CFTypeRef)
    }

    /// The window the app considers focused. Exists because an `NSWorkspace` activation notification
    /// names an app, not a window. Throws `AXUnanswered` from an app that said nothing either way.
    func focusedWindow() throws -> AXWindow? {
        try copyElement(element, AXKey.focusedWindow).map(AXWindow.init)
    }
}

/// A window's AX element and the attributes emira reads from it. Every property is a **round trip** —
/// synchronous Mach IPC into the owning app — so they are read once into an `ObservedWindow` and never
/// polled.
public struct AXWindow: @unchecked Sendable {

    /// The handle an `Effect.setFrame` writes to, which is why `WindowRegistry` holds onto it.
    let element: AXUIElement

    init(_ element: AXUIElement) {
        self.element = element
    }

    /// Read for display and rule matching; **never** for identity after binding — titles churn.
    public var title: String? { get throws { try readAttribute(element, AXKey.title) as? String } }

    /// `AXWindow` for an ordinary window, `AXSheet`/`AXPopover` for the attached kinds.
    public var role: String? { get throws { try readAttribute(element, AXKey.role) as? String } }

    /// The element this one hangs from — the window a sheet is attached to. An ordinary window answers
    /// its application, which is no window any registry holds, so a lookup can ask without the role.
    var parent: AXWindow? {
        get throws { try copyElement(element, AXKey.parent).map(AXWindow.init) }
    }

    /// `AXStandardWindow`, `AXDialog`, `AXFloatingWindow`, … The primary input to the tiling taxonomy.
    public var subrole: String? { get throws { try readAttribute(element, AXKey.subrole) as? String } }

    /// Whether the window is in the Dock. A minimized window leaves the strip like a close.
    public var isMinimized: Bool {
        get throws { try readAttribute(element, AXKey.minimized) as? Bool ?? false }
    }

    /// On a native full-screen Space, and therefore excluded from tiling entirely.
    public var isFullScreen: Bool {
        get throws { try readAttribute(element, AXKey.fullScreen) as? Bool ?? false }
    }
    /// `isFullScreen` with a read that failed told apart from a window that is not.
    public var fullScreen: Bool? { copyAttribute(element, AXKey.fullScreen) as? Bool }

    /// Whether this window can ever be its application's *main* one — `AXMain`'s **settability**, not its
    /// value. AppKit exposes the attribute as writable only where `NSWindow.canBecomeMain` is true, so
    /// `false` is the framework saying this surface is not a primary window and never will be.
    public var canBecomeMain: Bool { get throws { try isSettable(element, AXKey.main) } }

    /// `AXSize`'s **settability**: AppKit exposes it as writable only on a window whose style mask is
    /// resizable. A round trip, and asked of every window at first sight.
    public var isResizable: Bool { get throws { try isSettable(element, AXKey.size) } }

    /// Any stoplight button, or the title bar's own text: a unified toolbar hides the title, and a titled
    /// window that is neither closable, miniaturizable nor resizable lists no buttons. Up to four round
    /// trips, short-circuiting.
    public var hasTitleBar: Bool {
        get throws {
            try [AXKey.closeButton, AXKey.titleUIElement, AXKey.minimizeButton, AXKey.zoomButton].contains {
                try copyElement(element, $0) != nil
            }
        }
    }

    /// Whether the window has a full-screen button: it can be a full-screen Space's main window, which is
    /// a document window's trait and never a dialog's. One round trip.
    public var canFullScreen: Bool {
        get throws { try copyElement(element, AXKey.fullScreenButton) != nil }
    }

    /// A destroyed element answers `kAXErrorInvalidUIElement` to everything, so any attribute would do;
    /// `role` is the cheapest. `nil` from an app that did not answer, whose window may be either.
    public var isAlive: Bool? { try? role != nil }

    /// Core (top-left, global) coordinates — no flip, see the file header. Position and size are two
    /// round trips; a window answering one and not the other is unplaceable, so the pair is
    /// all-or-nothing.
    public var frame: Rect? {
        get throws {
            guard let origin = try axValue(element, AXKey.position, .cgPoint, CGPoint.zero),
                  let size = try axValue(element, AXKey.size, .cgSize, CGSize.zero)
            else { return nil }
            return Rect(x: Double(origin.x), y: Double(origin.y),
                        width: Double(size.width), height: Double(size.height))
        }
    }

    /// `frame` for a caller that has to tell a window with none from an app that said nothing.
    var frameRead: FrameRead {
        do { return try frame.map(FrameRead.frame) ?? .gone } catch { return .unanswered }
    }

    /// Every attribute emira cares about in one pass: nine round trips, once, at first sight, and up to
    /// five more only where the classifier needs them.
    ///
    /// `nil` when the element has no readable frame, or is not a window at all — `kAXWindowsAttribute`
    /// is not the pure list its name promises, e.g. Finder answers it with the desktop, an
    /// `AXScrollArea`. Dropped here rather than reported unbound, since it will never bind.
    ///
    /// Throws `AXUnanswered` from an app that stops partway: half a description decides a role wrongly.
    public func snapshot(bundleId: String) throws -> ObservedWindow? {
        guard let role = try WindowRole(axRole: role, axSubrole: subrole, isFullScreen: isFullScreen,
                                        canBecomeMain: canBecomeMain, isResizable: isResizable,
                                        hasTitleBar: hasTitleBar, canFullScreen: canFullScreen),
              let frame = try frame
        else { return nil }
        return ObservedWindow(
            pid: ownerPid,
            bundleId: bundleId,
            title: try title ?? "",
            role: role,
            frame: frame,
            isMinimized: try isMinimized,
            number: try WindowNumber.of(element))
    }

    /// `snapshot`, with up to `timeout` for each call. Set on this element alone and lifted after, since
    /// this is the element writes go through.
    public func snapshot(bundleId: String, within timeout: Float) throws -> ObservedWindow? {
        AXUIElementSetMessagingTimeout(element, timeout)
        defer { AXUIElementSetMessagingTimeout(element, 0) }
        return try snapshot(bundleId: bundleId)
    }

    @discardableResult
    func setPosition(_ point: Point) -> Bool {
        var value = CGPoint(x: point.x, y: point.y)
        guard let boxed = AXValueCreate(.cgPoint, &value) else { return false }
        return setAttribute(element, AXKey.position, boxed)
    }

    @discardableResult
    func setSize(_ size: Size) -> Bool {
        var value = CGSize(width: size.width, height: size.height)
        guard let boxed = AXValueCreate(.cgSize, &value) else { return false }
        return setAttribute(element, AXKey.size, boxed)
    }

    /// Put the window at `rect` and report what actually happened.
    ///
    /// Size before position, because the dangerous clamp is positional: AppKit refuses to put a window
    /// where its *current* size wouldn't fit, so shrinking before moving is what makes the move land.
    /// The frame is then read back and re-asserted only if reality disagrees.
    ///
    /// `accepted` is the app's verdict on the *write* (`Event.axFailed`); `actual` is where it ended up,
    /// which may differ — a terminal snapping to character cells accepts every write and lands
    /// elsewhere. `actual` is `nil` whenever the window stopped answering, on either read.
    ///
    /// `crossing` is a write onto another display: its app clamps to the display it left until it notices
    /// the move, turns of its run loop later, so the corrective pass waits that out (`crossingSettle`).
    func place(at rect: Rect, crossing: Bool = false) -> (accepted: Bool, actual: Rect?) {
        var accepted = setSize(rect.size)
        accepted = setPosition(rect.origin) && accepted
        guard let landed = try? frame else { return (accepted, nil) }
        guard !landed.isClose(to: rect, within: Tolerance.landing) else { return (accepted, landed) }
        // A corrective pass, same order: the size write may have been clamped against the *old* position.
        // One — an app that refuses twice asserts a constraint we may not override — but across displays
        // a pass the app was not ready for is no refusal, so a crossing gets three, each waiting longer.
        var actual: Rect?
        for pass in 0..<(crossing ? Self.crossingPasses : 1) {
            if crossing { usleep(Self.crossingSettle * useconds_t(pass + 1)) }
            accepted = setSize(rect.size) && accepted
            accepted = setPosition(rect.origin) && accepted
            // `landed` cannot stand in for a read that fails here: it predates two writes whose whole
            // purpose is to move the window, so a corrective pass that worked would report as drift.
            actual = try? frame
            guard let now = actual, !now.isClose(to: rect, within: Tolerance.landing) else { break }
        }
        return (accepted, actual)
    }

    /// How long a crossing's first corrective pass waits for its app to notice the new display, in
    /// microseconds — an AppKit window needs ~20 ms — and how many passes it gets, each waiting longer.
    static let crossingSettle: useconds_t = 25_000
    static let crossingPasses = 3

    /// Main + focused + front of its own stack. All three, because apps honor different subsets.
    /// Bringing the *app* forward is the caller's job and must happen after this: activation surfaces
    /// whichever window is `AXMain` at that moment.
    @discardableResult
    func makeKey() -> Bool {
        let isMain = setAttribute(element, AXKey.main, true as CFTypeRef)
        // Best-effort: plenty of apps expose `AXFocused` as read-only, and refusing it is not a failure.
        _ = setAttribute(element, AXKey.focused, true as CFTypeRef)
        let raised = performAction(element, AXAction.raise)
        return isMain || raised
    }

    /// Front of the app's stack, without touching keyboard focus.
    @discardableResult
    func raise() -> Bool {
        performAction(element, AXAction.raise)
    }

    /// Press the window's close button, as clicking the red dot would: the app runs its own close path, so
    /// an unsaved document still gets its sheet. `false` for a window with no button, and the window going
    /// is a destroy observation, never this answer. Throws `AXUnanswered` with nothing pressed.
    @discardableResult
    func close() throws -> Bool {
        guard let button = try copyElement(element, AXKey.closeButton) else { return false }
        return performAction(button, AXAction.press)
    }

    /// Not IPC — `AXUIElementGetPid` reads it out of the element — so it is free and cannot time out.
    /// Internal because an observer callback is handed an element with no other context.
    var ownerPid: pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }
}

// Element identity (the observers' lookup key)

extension AXWindow: Hashable {

    /// What lets an AX notification become a `WindowId` without private SPI: the callback hands back
    /// only the element, and `WindowRegistry.id(for:)` reverse-maps it.
    ///
    /// `CFEqual` is required, not convenient — `AXUIElement` implements it structurally, so an element
    /// fetched at enumeration and one arriving with a destroy notification compare equal despite being
    /// distinct allocations. Pointer identity would silently never match.
    public static func == (lhs: AXWindow, rhs: AXWindow) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }
}

extension WindowRole {

    /// Classify an AX element: only `.standard` tiles, everything else floats — or `nil` if this is not
    /// a window at all.
    ///
    /// `nil` for an unrecognized *role*, and for app chrome carrying an `NSWindow`: no title bar *and* not
    /// resizable unless it is an `AXUnknown` that can be main, or `AXUnknown` *and* never main. The last
    /// three arguments are round trips, read only where they decide.
    public init?(axRole: String?, axSubrole: String?, isFullScreen: Bool,
                 canBecomeMain: @autoclosure () throws -> Bool,
                 isResizable: @autoclosure () throws -> Bool,
                 hasTitleBar: @autoclosure () throws -> Bool,
                 canFullScreen: @autoclosure () throws -> Bool) rethrows {
        switch axRole {
        case "AXWindow":  break                       // an ordinary window; shape, then subrole, decide
        case "AXSheet":   self = isFullScreen ? .other : .sheet;   return
        case "AXPopover": self = isFullScreen ? .other : .popover; return
        default:          return nil                  // not a window (Finder's desktop, and friends)
        }
        if isFullScreen {
            self = .other
            return
        }
        // A toolkit with its own AX tree answers `AXUnknown` for an ordinary window, and its settable
        // `AXMain` is the half to believe whatever the shape: a JVM draws its dialogs undecorated and fixed.
        let unknownButMain = try axSubrole == "AXUnknown" && canBecomeMain()
        if try !unknownButMain && !isResizable() && !hasTitleBar() { return nil }   // app chrome
        switch axSubrole {
        case "AXStandardWindow":       self = .standard
        // A main window a modal is blocking answers `AXDialog` (AppKit derives it from `canBecomeMain`),
        // and only its full-screen button gives it away.
        case "AXDialog":               self = try canFullScreen() ? .standard : .dialog
        case "AXSystemDialog":         self = .dialog
        case "AXFloatingWindow":       self = .panel
        case "AXSystemFloatingWindow": self = .panel
        case "AXUnknown" where !unknownButMain: return nil   // app chrome, not a window
        default:                       self = .other
        }
    }

    /// Classify a window with no full-screen button to ask about.
    public init?(axRole: String?, axSubrole: String?, isFullScreen: Bool,
                 canBecomeMain: @autoclosure () throws -> Bool,
                 isResizable: @autoclosure () throws -> Bool,
                 hasTitleBar: @autoclosure () throws -> Bool) rethrows {
        try self.init(axRole: axRole, axSubrole: axSubrole, isFullScreen: isFullScreen,
                      canBecomeMain: canBecomeMain(), isResizable: isResizable(),
                      hasTitleBar: hasTitleBar(), canFullScreen: false)
    }
}

// CF bridging (the +1/+0 boundary)

/// A *Copy* function: it hands back a +1 reference that Swift's `CFTypeRef?` binding takes ownership of.
/// Throws `AXUnanswered` for `.cannotComplete`; every other `AXError` is the app's answer, and is `nil`.
private func readAttribute(_ element: AXUIElement, _ name: String) throws -> CFTypeRef? {
    var value: CFTypeRef?
    switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
    case .success: return value
    case .cannotComplete: throw AXUnanswered()
    default: return nil
    }
}

/// `readAttribute` for a caller with nothing to do about a timeout.
private func copyAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    try? readAttribute(element, name)
}

/// An attribute whose value is another element — a window's buttons, its title text — or `nil` when
/// it answers with anything else.
private func copyElement(_ element: AXUIElement, _ name: String) throws -> AXUIElement? {
    guard let raw = try readAttribute(element, name), CFGetTypeID(raw) == AXUIElementGetTypeID() else {
        return nil
    }
    return (raw as! AXUIElement)
}

/// Whether an attribute can be *written*, a different question from what it currently reads. A round
/// trip like any other, and `readAttribute`'s split: any other `AXError` is `false`, since an element
/// that cannot answer the question cannot be written either.
private func isSettable(_ element: AXUIElement, _ name: String) throws -> Bool {
    var settable: DarwinBoolean = false
    switch AXUIElementIsAttributeSettable(element, name as CFString, &settable) {
    case .success: return settable.boolValue
    case .cannotComplete: throw AXUnanswered()
    default: return false
    }
}

/// **Not** a *Copy* function — it borrows the value, so there is no +1 to balance here.
@discardableResult
private func setAttribute(_ element: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
    AXUIElementSetAttributeValue(element, name as CFString, value) == .success
}

@discardableResult
private func performAction(_ element: AXUIElement, _ name: String) -> Bool {
    AXUIElementPerformAction(element, name as CFString) == .success
}

/// Copy an attribute boxed in an `AXValue` (points, sizes) and unwrap it. The `CFGetTypeID` check is
/// load-bearing: `AXValueGetValue` reinterprets its out-parameter according to the `type` it is told, so
/// an app answering `AXPosition` with a string yields a garbage frame rather than `nil`.
///
/// `BitwiseCopyable` is the precondition the C call already assumes: it blits `type`-many bytes over
/// `out` with no regard for what lives there, which is only sound for a type holding no references.
/// Stating it lets the compiler check our callers instead of warning about the raw-pointer conversion.
private func axValue<T: BitwiseCopyable>(
    _ element: AXUIElement, _ name: String, _ type: AXValueType, _ zero: T
) throws -> T? {
    guard let raw = try readAttribute(element, name), CFGetTypeID(raw) == AXValueGetTypeID() else {
        return nil
    }
    var out = zero
    guard AXValueGetValue(raw as! AXValue, type, &out) else { return nil }
    return out
}
