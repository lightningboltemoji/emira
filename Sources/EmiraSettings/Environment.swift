import AppKit

@MainActor
final class SettingsEnvironment {

    /// Every `CGColor` was resolved when its layer was built, so a switch means restyling.
    var onAppearance: (@MainActor () -> Void)?
    var onScreens: (@MainActor () -> Void)?
    var onMotionPreference: (@MainActor () -> Void)?

    static var prefersReducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var appearanceObserver: NSKeyValueObservation?
    /// The block form of `addObserver` registers a token, not `self`: `removeObserver(self)` removes
    /// nothing.
    private var tokens: [(NotificationCenter, any NSObjectProtocol)] = []

    func start() {
        // KVO rather than a notification: `effectiveAppearance` also changes for a per-app override.
        appearanceObserver = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.onAppearance?() }
        }
        let screens = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onScreens?() }
            }
        tokens.append((NotificationCenter.default, screens))

        let motion = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onMotionPreference?() }
            }
        tokens.append((NSWorkspace.shared.notificationCenter, motion))
    }

    func stop() {
        appearanceObserver?.invalidate()
        appearanceObserver = nil
        for (center, token) in tokens { center.removeObserver(token) }
        tokens = []
    }

    // The tokens are main-actor state, out of a `deinit`'s reach; `stop()` removes them.
    deinit { appearanceObserver?.invalidate() }
}
