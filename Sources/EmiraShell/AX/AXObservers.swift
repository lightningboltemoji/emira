import AppKit
import ApplicationServices
import EmiraCore
import Foundation

// AX delivers window creation and in-app focus changes only to registrations on the application element,
// and destruction, movement and miniaturisation only to registrations on the window element; registered
// on the wrong one, a notification silently never comes. `AXObserverCreate` is local, but adding or
// removing a notification is a round trip that a busy or starting app answers with `.cannotComplete`, so
// it goes on the app's lane.

private enum AXNotification {

    static let application = [
        "AXWindowCreated",
        "AXFocusedWindowChanged",
        "AXMainWindowChanged",
    ]

    static let window = [
        "AXUIElementDestroyed",
        "AXWindowMoved",
        "AXWindowResized",
        "AXWindowMiniaturized",
        "AXWindowDeminiaturized",
    ]

    static let windowCreated = "AXWindowCreated"
    static let focusedWindowChanged = "AXFocusedWindowChanged"
    static let mainWindowChanged = "AXMainWindowChanged"
    static let uiElementDestroyed = "AXUIElementDestroyed"
    static let windowMoved = "AXWindowMoved"
    static let windowResized = "AXWindowResized"
    static let windowMiniaturized = "AXWindowMiniaturized"
    static let windowDeminiaturized = "AXWindowDeminiaturized"
}

/// The `refcon` is unretained: the source owns every observer that could call this. The element is
/// wrapped and the name copied before the hop, since Swift 6 checks the crossing even on one thread.
private func axObserverCallback(_ observer: AXObserver, _ element: AXUIElement,
                                _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let source = Unmanaged<AXObservationSource>.fromOpaque(refcon).takeUnretainedValue()
    let window = AXWindow(element)
    let name = notification as String
    MainActor.assumeIsolated {
        source.received(name, about: window)
    }
}

/// Values, because `NSRunningApplication` isn't `Sendable` and can't cross into the main-actor hop.
private struct AppFacts: Sendable {
    let pid: pid_t
    let appId: String?
    let isRegular: Bool

    init?(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        else { return nil }
        pid = app.processIdentifier
        appId = app.appId
        isRegular = app.activationPolicy == .regular
    }

    var isSelfOrInvalid: Bool {
        pid <= 0 || pid == ProcessInfo.processInfo.processIdentifier
    }
}

@MainActor
public final class AXObservationSource: ObservationSource {

    /// Thread-safe by construction, which Swift can't see through a C type.
    private struct ObserverHandle: @unchecked Sendable {
        let observer: AXObserver
        let refcon: UnsafeMutableRawPointer
    }

    private let client: AXClient
    private let registry: WindowRegistry

    private var deliver: (@MainActor (WorldObservation) -> Void)?

    private var observers: [pid_t: AXObserver] = [:]

    /// Holds the elements, so a closing window's notifications can be removed after the registry has
    /// forgotten it.
    private var watchedWindows: [pid_t: [WindowId: AXWindow]] = [:]

    private var workspaceTokens: [any NSObjectProtocol] = []

    /// Holds the app, since a KVO observation holds its object weakly and
    /// `NSRunningApplication(processIdentifier:)` mints a fresh one per call. A class so `deinit`
    /// invalidates while the app is still alive: a registration outliving its object crashes.
    private final class AppWatch {
        let app: NSRunningApplication
        let tokens: [NSKeyValueObservation]

        init(app: NSRunningApplication, tokens: [NSKeyValueObservation]) {
            self.app = app
            self.tokens = tokens
        }

        deinit { tokens.forEach { $0.invalidate() } }
    }

    /// Separate from `observers`: an `AXObserver` registration can fail and be retried, while these
    /// can't fail and mustn't be registered twice.
    private var appWatches: [pid_t: AppWatch] = [:]

    private var buttonMonitor: Any?
    private var motionMonitor: Any?

    public init(client: AXClient, registry: WindowRegistry) {
        self.client = client
        self.registry = registry
    }

    // No `deinit` teardown: a `@MainActor` class is `Sendable`, so its `deinit` is nonisolated and may
    // not touch isolated state. The tokens and the mouse monitor capture `self` weakly anyway.

    public func start(_ deliver: @escaping @MainActor (WorldObservation) -> Void) {
        self.deliver = deliver
        observeWorkspace()
        observeMouse()
    }

    public func watch(app target: ScanTarget, then completion: @escaping @MainActor (Bool) -> Void) {
        // Ahead of the guard: it has its own idempotence, and an app whose observer is already up must
        // not be left without it.
        observeApp(target.pid)
        if observers[target.pid] != nil {
            completion(true)
            return
        }
        var created: AXObserver?
        guard AXObserverCreate(target.pid, axObserverCallback, &created) == .success,
              let observer = created
        else {
            // Usually an app that is still starting; `WorldWatcher` retries.
            completion(false)
            return
        }
        // `.commonModes`, not `.defaultMode`: the main run loop switches modes while a menu or a
        // window-resize loop tracks, and going deaf for that long resumes with a stale world.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[target.pid] = observer

        let handle = ObserverHandle(observer: observer, refcon: selfPointer())
        client.perform(app: target.pid) { application in
            var ok = true
            for name in AXNotification.application {
                let result = AXObserverAddNotification(
                    handle.observer, application.element, name as CFString, handle.refcon)
                ok = (result == .success) && ok
            }
            return ok
        } then: { [weak self] ok in
            // The observer alone. A refusal is not the app quitting, and only that takes the lane.
            if !ok { self?.dropObserver(of: target.pid) }
            completion(ok)
        }
    }

    public func watch(windows ids: [WindowId], of app: pid_t) {
        guard let observer = observers[app] else { return }
        var fresh: [WindowId: AXWindow] = [:]
        for id in ids where watchedWindows[app]?[id] == nil {
            // A mismatched pair would register on the wrong app's observer, and the window would
            // silently go unobserved.
            guard let record = registry.record(id), record.pid == app else { continue }
            fresh[id] = record.element
        }
        guard !fresh.isEmpty else { return }
        watchedWindows[app, default: [:]].merge(fresh) { existing, _ in existing }

        // A failed registration is rolled back so it can be retried: left marked, the window would never
        // report its destroy, and the strip would carry an empty slot for good.
        let handle = ObserverHandle(observer: observer, refcon: selfPointer())
        let elements = fresh
        client.perform(app: app) { _ in
            elements.compactMap { id, element in
                var ok = true
                for name in AXNotification.window {
                    let result = AXObserverAddNotification(
                        handle.observer, element.element, name as CFString, handle.refcon)
                    // A registration that timed out lands all the same, and this is the retry finding it.
                    ok = (result == .success || result == .notificationAlreadyRegistered) && ok
                }
                return ok ? nil : id
            }
        } then: { [weak self] failed in
            for id in failed { self?.watchedWindows[app]?[id] = nil }
        }
    }

    public func unwatch(window id: WindowId, of app: pid_t) {
        guard let element = watchedWindows[app]?.removeValue(forKey: id),
              let observer = observers[app]
        else { return }
        let handle = ObserverHandle(observer: observer, refcon: selfPointer())
        client.perform(app: app) { _ in
            // The element is usually already dead and every removal fails. The ones that come off keep a
            // long-lived app from accumulating a set per window.
            for name in AXNotification.window {
                _ = AXObserverRemoveNotification(handle.observer, element.element, name as CFString)
            }
        } then: { _ in }
    }

    public func unwatch(app pid: pid_t) {
        dropObserver(of: pid)
        client.forget(app: pid)
    }

    private func dropObserver(of pid: pid_t) {
        watchedWindows[pid] = nil
        appWatches[pid] = nil
        if let observer = observers.removeValue(forKey: pid) {
            // Releasing the observer invalidates every registration it holds.
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    public func readFrame(of id: WindowId, then completion: @escaping @MainActor (FrameRead) -> Void) {
        guard let record = registry.record(id) else {
            completion(.gone)
            return
        }
        let element = record.element
        client.perform(app: record.pid) { _ in
            element.frameRead
        } then: { read in
            completion(read)
        }
    }

    public func isFullScreen(_ id: WindowId, then completion: @escaping @MainActor (Bool?) -> Void) {
        guard let record = registry.record(id) else { return completion(nil) }
        let element = record.element
        client.perform(app: record.pid) { _ in
            element.fullScreen
        } then: { completion($0) }
    }

    public func isAlive(_ id: WindowId, then completion: @escaping @MainActor (Bool?) -> Void) {
        // A window the registry has forgotten is one we were already told about — a free answer.
        guard let record = registry.record(id) else {
            completion(false)
            return
        }
        let element = record.element
        client.perform(app: record.pid) { _ in
            element.isAlive
        } then: { alive in
            completion(alive)
        }
    }

    public func focusedWindow(of pid: pid_t,
                              then completion: @escaping @MainActor (FocusedWindowRead) -> Void) {
        client.perform(app: pid) { application in
            Result {
                try application.focusedWindow().map { window in
                    (window, Result { try window.parent })
                }
            }
        } then: { [weak self] read in
            guard let self, case .success(let focused) = read else { return completion(.unanswered) }
            guard let (window, parent) = focused else { return completion(.unreadable) }
            if let id = registry.id(for: window) { return completion(.window(id)) }
            // A window with no id may be a sheet, so without an answer about its parent it isn't yet
            // focus on nothing.
            guard case .success(let above) = parent else { return completion(.unanswered) }
            completion(.window(above.flatMap { registry.id(for: $0) }))
        }
    }

    fileprivate func received(_ notification: String, about element: AXWindow) {
        switch notification {
        case AXNotification.windowCreated:
            deliver?(.windowAppeared(element.ownerPid))

        case AXNotification.mainWindowChanged:
            // Selecting a tab the group has shown before posts only this, never `AXWindowCreated` or
            // `AXFocusedWindowChanged`, so it's the sole notice that the window standing for a group has
            // changed. An element we don't manage means the app's window set may have moved under us,
            // which only a re-scan can say.
            guard let id = registry.id(for: element) else {
                deliver?(.windowAppeared(element.ownerPid))
                return
            }
            deliver?(.windowBecameMain(id))

        case AXNotification.focusedWindowChanged:
            guard let id = registry.id(for: element) else {
                deliver?(.focusMovedUnmanaged(element.ownerPid, element: element))
                return
            }
            deliver?(.focusMoved(id))

        case AXNotification.uiElementDestroyed:
            guard let id = registry.id(for: element) else { return }
            deliver?(.windowVanished(id))

        case AXNotification.windowMoved, AXNotification.windowResized:
            guard let id = registry.id(for: element) else { return }
            deliver?(.windowMoved(id))

        case AXNotification.windowMiniaturized:
            guard let id = registry.id(for: element) else { return }
            deliver?(.windowMinimized(id))

        case AXNotification.windowDeminiaturized:
            guard let id = registry.id(for: element) else { return }
            deliver?(.windowDeminimized(id))

        default:
            break
        }
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                               object: nil, queue: .main) { [weak self] note in
                guard let facts = AppFacts(note) else { return }
                MainActor.assumeIsolated { self?.launched(facts) }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                               object: nil, queue: .main) { [weak self] note in
                guard let facts = AppFacts(note) else { return }
                MainActor.assumeIsolated {
                    // No `.regular` filter: an app's activation policy at *death* is not reliably the
                    // one it had in life, and the response to an unknown pid is nothing anyway.
                    self?.deliver?(.appTerminated(facts.pid))
                }
            },
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                               object: nil, queue: .main) { [weak self] note in
                guard let facts = AppFacts(note) else { return }
                MainActor.assumeIsolated { self?.activated(facts) }
            },
        ]
    }

    private func observeApp(_ pid: pid_t) {
        guard appWatches[pid] == nil,
              let app = NSRunningApplication(processIdentifier: pid) else { return }
        appWatches[pid] = AppWatch(app: app, tokens: [
            app.observe(\.activationPolicy, options: [.new]) { [weak self] app, _ in
                // `.accessory` isn't a departure: an agent with a window is a fine place for focus.
                guard app.activationPolicy == .prohibited else { return }
                self?.fromLaunchServices(.appDeparting(pid))
            },
            app.observe(\.isHidden, options: [.new]) { [weak self] app, _ in
                self?.fromLaunchServices(app.isHidden ? .appHidden(pid) : .appUnhidden(pid))
            },
        ])
    }

    /// KVO calls back on whichever thread mutated the property: the main one is observed, not promised.
    private nonisolated func fromLaunchServices(_ observation: WorldObservation) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { deliver?(observation) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.deliver?(observation) } }
        }
    }

    /// A global monitor never sees events bound for our own windows, and the Accessibility grant
    /// already covers it. One monitor for both ends of a drag: a down without its up would leave the core
    /// reading every frame change as a hand.
    private func observeMouse() {
        let masks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown,
                                            .leftMouseUp, .rightMouseUp]
        buttonMonitor = NSEvent.addGlobalMonitorForEvents(matching: masks) { [weak self] event in
            let down = event.type == .leftMouseDown || event.type == .rightMouseDown
            MainActor.assumeIsolated { self?.deliver?(down ? .mouseDown : .mouseUp) }
        }
    }

    /// A monitor of its own, installed only while something wants it: motion fires at the pointer's
    /// sample rate. Answers whether the pointer is now observed, which both pointer settings are clamped
    /// against, since the only exit from a hidden pointer is seeing it move. Callable before `start`,
    /// which waits on the config; samples before then are dropped.
    ///
    /// Moving with a button held posts `*MouseDragged`, and a pointer hidden by a command must not
    /// survive a window drag. Locations come off the `CGEvent`, already in the core's space.
    @discardableResult
    public func observePointerMotion(_ observed: Bool) -> Bool {
        guard observed != (motionMonitor != nil) else { return motionMonitor != nil }
        guard observed else {
            motionMonitor.map(NSEvent.removeMonitor)
            motionMonitor = nil
            return false
        }
        let masks: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged,
                                            .otherMouseDragged]
        motionMonitor = NSEvent.addGlobalMonitorForEvents(matching: masks) { [weak self] event in
            MainActor.assumeIsolated {
                guard let location = event.cgEvent?.location else { return }
                self?.deliver?(.pointerMoved(Point(x: Double(location.x), y: Double(location.y))))
            }
        }
        return motionMonitor != nil
    }

    /// The same filter as `AXWindowSource.applications()`: the two have to agree about which apps exist.
    private func launched(_ app: AppFacts) {
        guard app.isRegular, !app.isSelfOrInvalid, let appId = app.appId else { return }
        deliver?(.appLaunched(ScanTarget(pid: app.pid, bundleId: appId)))
    }

    /// Whatever its activation policy: this means the cursor has a new owner, which is as true of an
    /// accessory app.
    private func activated(_ app: AppFacts) {
        guard !app.isSelfOrInvalid else { return }
        deliver?(.appActivated(app.pid))
    }

    private func selfPointer() -> UnsafeMutableRawPointer {
        Unmanaged.passUnretained(self).toOpaque()
    }
}
