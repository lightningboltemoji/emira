import ApplicationServices
import EmiraCore
import Foundation

// `@unchecked Sendable` is sound: an `AXUIElement` is an immutable CF handle, and the AX client API is
// callable from any thread.

// Literals rather than the `kAX…` constants: the SDK exports some as Swift `String`s and omits others
// entirely (`AXFullScreen` has none).
private enum AXKey {
    static let windows = "AXWindows"
    /// The application's own children: its windows, plus a menu bar the classifier drops.
    static let children = "AXChildren"
    static let title = "AXTitle"
    static let role = "AXRole"
    static let subrole = "AXSubrole"
    static let position = "AXPosition"
    static let size = "AXSize"
    static let minimized = "AXMinimized"
    static let fullScreen = "AXFullScreen"
    static let main = "AXMain"
    static let focused = "AXFocused"
    static let enhancedUserInterface = "AXEnhancedUserInterface"
    static let focusedWindow = "AXFocusedWindow"
    static let frontmost = "AXFrontmost"
    static let parent = "AXParent"
    /// The title bar's parts are attributes of the window, not a walk below it.
    static let closeButton = "AXCloseButton"
    static let minimizeButton = "AXMinimizeButton"
    static let zoomButton = "AXZoomButton"
    static let fullScreenButton = "AXFullScreenButton"
    static let titleUIElement = "AXTitleUIElement"
}

/// Thrown by the reads that decide something, so a window's silence is never taken for what it is.
struct AXUnanswered: Error {}

private enum AXAction {
    static let raise = "AXRaise"
    static let press = "AXPress"
}

public struct AXApplication: @unchecked Sendable {

    public let pid: pid_t

    let element: AXUIElement

    /// `AXUIElementCreateApplication` performs no IPC, so this is safe on the main actor; every read
    /// through it is not.
    public init(pid: pid_t) {
        self.pid = pid
        self.element = AXUIElementCreateApplication(pid)
    }

    var isEnhancedUserInterfaceOn: Bool {
        copyAttribute(element, AXKey.enhancedUserInterface) as? Bool ?? false
    }

    @discardableResult
    func setEnhancedUserInterface(_ on: Bool) -> Bool {
        setAttribute(element, AXKey.enhancedUserInterface, on as CFTypeRef)
    }

    /// Only an empty answer is asked again as `AXChildren`. A failed read is usually the messaging
    /// timeout, and a second would double what a hung app costs its lane.
    public func windows() -> [AXWindow] {
        guard let listed = copyAttribute(element, AXKey.windows) as? [AXUIElement] else { return [] }
        guard listed.isEmpty else { return listed.map(AXWindow.init) }
        let children = copyAttribute(element, AXKey.children) as? [AXUIElement] ?? []
        return children.map(AXWindow.init)
    }

    func makeFrontmost() -> Bool {
        setAttribute(element, AXKey.frontmost, true as CFTypeRef)
    }

    func focusedWindow() throws -> AXWindow? {
        try copyElement(element, AXKey.focusedWindow).map(AXWindow.init)
    }
}

/// Every property is a round trip into the owning app, so a window is read once into an `ObservedWindow`
/// and never polled.
public struct AXWindow: @unchecked Sendable {

    let element: AXUIElement

    init(_ element: AXUIElement) {
        self.element = element
    }

    /// Read for display and rule matching, never for identity: titles churn.
    public var title: String? { get throws { try readAttribute(element, AXKey.title) as? String } }

    public var role: String? { get throws { try readAttribute(element, AXKey.role) as? String } }

    /// A sheet's window. An ordinary window answers its application, which no registry holds, so a lookup
    /// can ask without checking the role.
    var parent: AXWindow? {
        get throws { try copyElement(element, AXKey.parent).map(AXWindow.init) }
    }

    public var subrole: String? { get throws { try readAttribute(element, AXKey.subrole) as? String } }

    public var isMinimized: Bool {
        get throws { try readAttribute(element, AXKey.minimized) as? Bool ?? false }
    }

    public var isFullScreen: Bool {
        get throws { try readAttribute(element, AXKey.fullScreen) as? Bool ?? false }
    }
    /// `nil` where the read failed.
    public var fullScreen: Bool? { copyAttribute(element, AXKey.fullScreen) as? Bool }

    /// `AXMain`'s settability, not its value: AppKit makes it writable only where
    /// `NSWindow.canBecomeMain` is true.
    public var canBecomeMain: Bool { get throws { try isSettable(element, AXKey.main) } }

    /// `AXSize`'s settability: AppKit makes it writable only on a window whose style mask is resizable.
    public var isResizable: Bool { get throws { try isSettable(element, AXKey.size) } }

    /// Any stoplight button, or the title bar's own text: a unified toolbar hides the title, and a titled
    /// window that is neither closable, miniaturizable nor resizable lists no buttons.
    public var hasTitleBar: Bool {
        get throws {
            try [AXKey.closeButton, AXKey.titleUIElement, AXKey.minimizeButton, AXKey.zoomButton].contains {
                try copyElement(element, $0) != nil
            }
        }
    }

    public var canFullScreen: Bool {
        get throws { try copyElement(element, AXKey.fullScreenButton) != nil }
    }

    /// A destroyed element answers `kAXErrorInvalidUIElement` to everything, so any attribute would do.
    /// `nil` from an app that did not answer.
    public var isAlive: Bool? { try? role != nil }

    public var frame: Rect? {
        get throws {
            guard let origin = try axValue(element, AXKey.position, .cgPoint, CGPoint.zero),
                  let size = try axValue(element, AXKey.size, .cgSize, CGSize.zero)
            else { return nil }
            return Rect(x: Double(origin.x), y: Double(origin.y),
                        width: Double(size.width), height: Double(size.height))
        }
    }

    var frameRead: FrameRead {
        do { return try frame.map(FrameRead.frame) ?? .gone } catch { return .unanswered }
    }

    /// `nil` when the element has no readable frame or is no window, since it will never bind. Throws
    /// `AXUnanswered` from an app that stops partway: half a description decides a role wrongly.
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

    /// The timeout is set on this element alone and lifted after, since writes go through it too.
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

    /// Size before position: AppKit refuses to put a window where its current size wouldn't fit, so
    /// shrinking before moving is what makes the move land.
    ///
    /// `accepted` is the app's verdict on the write; `actual` is where the window ended up, which may
    /// differ (a terminal snapping to character cells accepts every write and lands elsewhere), and `nil`
    /// when it stopped answering. `crossing` is a write onto another display.
    func place(at rect: Rect, crossing: Bool = false) -> (accepted: Bool, actual: Rect?) {
        var accepted = setSize(rect.size)
        accepted = setPosition(rect.origin) && accepted
        guard let landed = try? frame else { return (accepted, nil) }
        guard !landed.isClose(to: rect, within: Tolerance.landing) else { return (accepted, landed) }
        // The size write may have been clamped against the old position. One corrective pass, since an
        // app that refuses twice asserts a constraint we may not override; across displays a pass the app
        // wasn't ready for is no refusal, so a crossing gets more, each waiting longer.
        var actual: Rect?
        for pass in 0..<(crossing ? Self.crossingPasses : 1) {
            if crossing { usleep(Self.crossingSettle * useconds_t(pass + 1)) }
            accepted = setSize(rect.size) && accepted
            accepted = setPosition(rect.origin) && accepted
            // Not `landed` for a read that fails here: it predates two writes that moved the window, so a
            // corrective pass that worked would report as drift.
            actual = try? frame
            guard let now = actual, !now.isClose(to: rect, within: Tolerance.landing) else { break }
        }
        return (accepted, actual)
    }

    /// An AppKit window notices a new display about 20 ms after the move.
    static let crossingSettle: useconds_t = 25_000
    static let crossingPasses = 3

    /// All three, because apps honour different subsets. Activate the app after this: activation
    /// surfaces whichever window is `AXMain` at that moment.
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

    /// The app runs its own close path, so an unsaved document still gets its sheet. `true` means pressed,
    /// not closed: the window going is a destroy observation.
    @discardableResult
    func close() throws -> Bool {
        guard let button = try copyElement(element, AXKey.closeButton) else { return false }
        return performAction(button, AXAction.press)
    }

    /// Not IPC, so free, and it can't time out.
    var ownerPid: pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }
}

extension AXWindow: Hashable {

    /// `CFEqual`, not pointer identity: an element fetched at enumeration and one arriving with a
    /// notification are distinct allocations that compare equal.
    public static func == (lhs: AXWindow, rhs: AXWindow) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }
}

extension WindowRole {

    /// `nil` for anything that isn't a window. The closures are round trips, read only where they decide.
    public init?(axRole: String?, axSubrole: String?, isFullScreen: Bool,
                 canBecomeMain: @autoclosure () throws -> Bool,
                 isResizable: @autoclosure () throws -> Bool,
                 hasTitleBar: @autoclosure () throws -> Bool,
                 canFullScreen: @autoclosure () throws -> Bool) rethrows {
        switch axRole {
        case "AXWindow":  break
        case "AXSheet":   self = isFullScreen ? .other : .sheet;   return
        case "AXPopover": self = isFullScreen ? .other : .popover; return
        default:          return nil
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
        case "AXUnknown" where !unknownButMain: return nil   // app chrome
        default:                       self = .other
        }
    }

    public init?(axRole: String?, axSubrole: String?, isFullScreen: Bool,
                 canBecomeMain: @autoclosure () throws -> Bool,
                 isResizable: @autoclosure () throws -> Bool,
                 hasTitleBar: @autoclosure () throws -> Bool) rethrows {
        try self.init(axRole: axRole, axSubrole: axSubrole, isFullScreen: isFullScreen,
                      canBecomeMain: canBecomeMain(), isResizable: isResizable(),
                      hasTitleBar: hasTitleBar(), canFullScreen: false)
    }
}

private func readAttribute(_ element: AXUIElement, _ name: String) throws -> CFTypeRef? {
    var value: CFTypeRef?
    switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
    case .success: return value
    case .cannotComplete: throw AXUnanswered()
    default: return nil
    }
}

private func copyAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    try? readAttribute(element, name)
}

private func copyElement(_ element: AXUIElement, _ name: String) throws -> AXUIElement? {
    guard let raw = try readAttribute(element, name), CFGetTypeID(raw) == AXUIElementGetTypeID() else {
        return nil
    }
    return (raw as! AXUIElement)
}

private func isSettable(_ element: AXUIElement, _ name: String) throws -> Bool {
    var settable: DarwinBoolean = false
    switch AXUIElementIsAttributeSettable(element, name as CFString, &settable) {
    case .success: return settable.boolValue
    case .cannotComplete: throw AXUnanswered()
    default: return false
    }
}

@discardableResult
private func setAttribute(_ element: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
    AXUIElementSetAttributeValue(element, name as CFString, value) == .success
}

@discardableResult
private func performAction(_ element: AXUIElement, _ name: String) -> Bool {
    AXUIElementPerformAction(element, name as CFString) == .success
}

/// The `CFGetTypeID` check is load-bearing: `AXValueGetValue` reinterprets its out-parameter as the
/// `type` it is told, so an app answering `AXPosition` with a string would yield a garbage frame. `T` is
/// `BitwiseCopyable` because the call blits bytes over `out`.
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
