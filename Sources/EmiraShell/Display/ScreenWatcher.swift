import AppKit
import EmiraCore

// macOS reports every reconfiguration (a display plugged in, a resolution change, the Dock moving, a lid
// closing) as one notification with no payload, so the answer is always a fresh read. One read feeds
// every consumer: `visibleFrame` is live, and two reads could inset a cover and its strip differently.

/// `screens` and `monitors` are index-aligned.
@MainActor
public struct AttachedDisplays {
    public let screens: [NSScreen]
    public let geometry: ScreenGeometry
    public let monitors: [MonitorInfo]

    public static func current(_ screens: [NSScreen] = NSScreen.screens) -> AttachedDisplays {
        let geometry = ScreenGeometry.current()
        return AttachedDisplays(screens: screens, geometry: geometry,
                                monitors: geometry.monitors(screens))
    }

    public var fastest: NSScreen? {
        screens.max { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond }
    }

    public var byId: [(monitor: MonitorId, screen: NSScreen, info: MonitorInfo)] {
        zip(monitors, screens).map { ($0.id, $1, $0) }
    }
}

@MainActor
public final class ScreenWatcher {

    public var onChange: (@MainActor (AttachedDisplays) -> Void)?

    private var observer: (any NSObjectProtocol)?

    public init() {}

    public func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?(AttachedDisplays.current()) }
        }
    }

    public func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}
