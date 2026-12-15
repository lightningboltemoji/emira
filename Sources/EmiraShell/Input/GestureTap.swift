import AppKit
import CoreGraphics
import EmiraCore

// A tap because a global `NSEvent` monitor never sees a gesture: touches go only to the frontmost app's
// views. `listenOnly`, so a hung emira can't stall the event stream; the cost is that macOS keeps its
// own three-finger gestures until the user turns them off.

/// Only this type: the others interleave into a swipe (a vertical one carries `magnify`, 30), and
/// `NSEvent(cgEvent:)` bridges them with no touches, which reads as the fingers leaving. At file scope
/// because the C callback can't form a function pointer from a closure naming `Self`.
private let gestureEventType: UInt32 = 29

/// Normalized pad units with `y` up, unflipped: only `x` and the magnitude of `y` are read. A feature
/// that took a sign off `y` would owe the flip.
public struct TouchSample: Sendable, Equatable {
    public let contacts: [Point]
    /// When the tap saw it, on the machine's monotonic clock (seconds).
    public let time: Double

    public init(contacts: [Point], time: Double) {
        self.contacts = contacts
        self.time = time
    }

    public var centre: Point? {
        guard !contacts.isEmpty else { return nil }
        let sum = contacts.reduce(Point(x: 0, y: 0)) { Point(x: $0.x + $1.x, y: $0.y + $1.y) }
        return Point(x: sum.x / Double(contacts.count), y: sum.y / Double(contacts.count))
    }
}

/// `install` returning `false` is a normal outcome, not an error. Samples arrive on the main actor, and
/// `remove` is idempotent.
@MainActor
public protocol GestureTapper: AnyObject {
    func install(_ onSample: @escaping @MainActor (TouchSample) -> Void) -> Bool

    func remove()
}

@MainActor
public final class CGGestureTap: GestureTapper {

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var onSample: (@MainActor (TouchSample) -> Void)?

    public init() {}

    public func install(_ onSample: @escaping @MainActor (TouchSample) -> Void) -> Bool {
        self.onSample = onSample
        guard tap == nil else { return true }

        let mask: CGEventMask = (1 as CGEventMask) << CGEventMask(gestureEventType)
        // `self` travels unretained as `userInfo`: it owns the tap, and retaining it would be a cycle.
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let tap = Unmanaged<CGGestureTap>.fromOpaque(context).takeUnretainedValue()
                // The window server reports a disabled tap only here, and only re-enabling revives it.
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MainActor.assumeIsolated { tap.reenable() }
                    return Unmanaged.passUnretained(event)
                }
                // `allTouches()` raises on a non-touch event and AppKit swallows the exception
                // mid-dispatch, leaving the handler half-run, so the type is the guard.
                guard type.rawValue == gestureEventType,
                      let bridged = NSEvent(cgEvent: event) else {
                    return Unmanaged.passUnretained(event)
                }
                MainActor.assumeIsolated { tap.deliver(bridged) }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            self.onSample = nil
            return false
        }

        self.tap = tap
        // The **main** run loop, so delivery lands on the main actor like every other source here.
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.source = source
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    public func remove() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        self.source = nil
        self.tap = nil
        onSample = nil
    }

    /// Reports the pad empty: the samples that would have closed an open episode were dropped.
    private func reenable() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
        onSample?(TouchSample(contacts: [], time: CACurrentMediaTime()))
    }

    private func deliver(_ event: NSEvent) {
        // Ended and cancelled contacts are fingers that have left; the pad reports them one frame more.
        let touching = event.allTouches().filter { $0.phase != .ended && $0.phase != .cancelled }
        onSample?(TouchSample(
            contacts: touching.map { Point(x: Double($0.normalizedPosition.x),
                                           y: Double($0.normalizedPosition.y)) },
            time: CACurrentMediaTime()))
    }
}
