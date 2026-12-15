import ApplicationServices
import CoreGraphics
import Foundation

// Screen Recording is needed only for the cover's pixels: `CGWindowListCopyWindowInfo`'s numbers, pids
// and bounds are unprivileged (only `kCGWindowName` is gated, and titles come from AX).

public enum Permissions {

    /// Two-valued because "not yet granted" and "refused" are indistinguishable through the public API.
    public enum Grant: Sendable, Equatable {
        case granted
        case denied

        public var isGranted: Bool { self == .granted }
    }

    /// Never cached: the answer changes while the process runs.
    public static var accessibility: Grant {
        AXIsProcessTrusted() ? .granted : .denied
    }

    /// Spelled out because the SDK exports `kAXTrustedCheckOptionPrompt` as a mutable C global, which
    /// Swift 6 refuses to read across concurrency domains.
    private static let promptOption = "AXTrustedCheckOptionPrompt"

    /// The grant as it stands now, which after a prompt is almost always `.denied`: the prompt is
    /// asynchronous.
    @discardableResult
    public static func requestAccessibility() -> Grant {
        AXIsProcessTrustedWithOptions([promptOption: true] as CFDictionary) ? .granted : .denied
    }

    /// Never stored by us: macOS periodically re-prompts users to keep allowing capture, and a cached
    /// `true` would cover the screen with nothing. A grant arriving while emira runs is never reported
    /// here (`probeScreenRecording`).
    public static var screenRecording: Grant {
        CGPreflightScreenCaptureAccess() ? .granted : .denied
    }

    @discardableResult
    public static func requestScreenRecording() -> Grant {
        CGRequestScreenCaptureAccess() ? .granted : .denied
    }

    public static let captureProbeFlag = "--probe-capture"

    /// The caller keeps at most one probe in flight. Under `swift run` the answer is the terminal's: TCC
    /// attributes a child to its responsible process.
    @MainActor
    public static func probeScreenRecording(_ completion: @escaping @MainActor (Grant) -> Void) {
        guard let path = Bundle.main.executablePath else { return completion(.denied) }
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: path)
        probe.arguments = [captureProbeFlag]
        probe.terminationHandler = { finished in
            let grant: Grant = finished.terminationStatus == 0 ? .granted : .denied
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(grant) } }
        }
        do {
            try probe.run()
        } catch {
            completion(.denied)
        }
    }
}
