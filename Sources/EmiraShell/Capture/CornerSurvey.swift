import CoreGraphics
import Foundation
import ScreenCaptureKit
import EmiraCore

// Keyed by window number: an unmanaged window has no `WindowId`, and a managed one ordered out and back
// in keeps its number while AX gives it a new id. Numbers are reused, so an answer lives only while its
// number is on screen (`retain`). Each window is filmed alone, since a child filmed with its family is
// its parent squeezed into its frame.

@MainActor
public protocol CornerMeter: AnyObject {
    func measure(_ number: CGWindowID, then: @escaping @MainActor (CornerReading?) -> Void)
}

@MainActor
public final class CornerSurvey {

    static let retryInterval: TimeInterval = 0.25
    /// A window caught opening, or before its app has drawn it, reads near or not at all.
    static let attemptLimit = 3

    private let meter: any CornerMeter
    private let scheduler: any DelayScheduler

    public var isIdle: @MainActor () -> Bool = { true }
    /// Also for a reading that only came to rest: at rest, it outranks a cover's taken animating.
    public var onMeasured: (@MainActor () -> Void)?

    private var corners: [CGWindowID: CornerReading] = [:]
    private var failures: [CGWindowID: Int] = [:]
    private var resting: Set<CGWindowID> = []
    private var queue: [CGWindowID] = []
    private var measuring: CGWindowID?
    private var retryPending = false

    public init(meter: any CornerMeter = SCKCornerMeter(),
                scheduler: any DelayScheduler = DispatchScheduler()) {
        self.meter = meter
        self.scheduler = scheduler
    }

    public func corner(of number: CGWindowID) -> CornerReading? { corners[number] }

    public func survey(_ numbers: [CGWindowID]) {
        for number in numbers where corners[number]?.isAtRest != true
            && failures[number, default: 0] < Self.attemptLimit
            && !resting.contains(number) && measuring != number && !queue.contains(number) {
            queue.append(number)
        }
        next()
    }

    public func resume() { next() }

    public func retain(_ live: Set<CGWindowID>) {
        corners = corners.filter { live.contains($0.key) }
        failures = failures.filter { live.contains($0.key) }
        resting.formIntersection(live)
        queue.removeAll { !live.contains($0) }
    }

    private func next() {
        guard measuring == nil, let number = queue.first else { return }
        guard isIdle() else { return retry() }
        queue.removeFirst()
        measuring = number
        meter.measure(number) { [weak self] corner in
            guard let self else { return }
            measuring = nil
            if let corner {
                let changed = corner != corners[number]
                corners[number] = corner
                if changed { onMeasured?() }
            }
            if corner?.isAtRest != true { rest(number) }
            next()
        }
    }

    private func rest(_ number: CGWindowID) {
        failures[number, default: 0] += 1
        guard failures[number, default: 0] < Self.attemptLimit else { return }
        resting.insert(number)
        scheduler.schedule(after: Self.retryInterval) { [weak self] in
            guard let self, resting.remove(number) != nil else { return }
            survey([number])
        }
    }

    private func retry() {
        guard !retryPending else { return }
        retryPending = true
        scheduler.schedule(after: Self.retryInterval) { [weak self] in
            self?.retryPending = false
            self?.next()
        }
    }
}

@MainActor
public final class SCKCornerMeter: CornerMeter {
    public init() {}

    public func measure(_ number: CGWindowID, then: @escaping @MainActor (CornerReading?) -> Void) {
        Task { then(await corner(ofWindow: number)) }
    }
}

/// File scope: ScreenCaptureKit's descriptors aren't `Sendable`.
private func corner(ofWindow number: CGWindowID) async -> CornerReading? {
    guard let content = try? await SCShareableContent.excludingDesktopWindows(true,
                                                                              onScreenWindowsOnly: true),
          let window = content.windows.first(where: { $0.windowID == number }),
          let shot = await surfaceShot(of: window, carryingChildren: false)
    else { return nil }
    return shot.corner
}
