import CoreGraphics
import EmiraCore
import Foundation

// A native tab group is one window. AX lists only the selected tab, and a switch announces nothing
// useful: selecting a never-shown tab posts `AXWindowCreated` for a window that already existed, and the
// tab it replaces is never destroyed. A background tab keeps the frame it was last shown at, since a
// write reaches only the selected tab, and the tab AppKit selects is given the group's frame.

public struct ObservedWindow: Sendable, Equatable {
    public let pid: pid_t
    public let bundleId: String
    public let title: String
    public let role: WindowRole
    public let frame: Rect
    public let isMinimized: Bool
    /// Narrows the entries on its frame; never a match on its own.
    public let number: CGWindowID?

    public init(pid: pid_t, bundleId: String, title: String, role: WindowRole,
                frame: Rect, isMinimized: Bool, number: CGWindowID? = nil) {
        self.pid = pid
        self.bundleId = bundleId
        self.title = title
        self.role = role
        self.frame = frame
        self.isMinimized = isMinimized
        self.number = number
    }
}

public struct WindowListEntry: Sendable, Equatable {
    /// The same integer as `SCWindow.windowID`.
    public let number: CGWindowID
    public let pid: pid_t
    public let frame: Rect
    public let isOnScreen: Bool
    /// An app can fade a window to nothing and keep it, and the server still lists it on screen.
    public let alpha: Double

    public init(number: CGWindowID, pid: pid_t, frame: Rect, isOnScreen: Bool = true, alpha: Double = 1) {
        self.number = number
        self.pid = pid
        self.frame = frame
        self.isOnScreen = isOnScreen
        self.alpha = alpha
    }

    public var isDrawn: Bool { isOnScreen && alpha > Self.invisibleAlpha }

    /// Not zero: AppKit's own fade on `orderOut` reads 0.0008 on its last frame before the server takes
    /// the window off screen, and an app's own fade lands wherever its curve does.
    public static let invisibleAlpha = 0.01

    /// `.optionAll`, not `.optionOnScreenOnly`: a minimized window still needs an identity.
    public static func current() -> [WindowListEntry] {
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return raw.compactMap { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, windowLevels.contains(layer),
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return WindowListEntry(
                number: number, pid: pid,
                frame: Rect(x: Double(rect.minX), y: Double(rect.minY),
                            width: Double(rect.width), height: Double(rect.height)),
                isOnScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false,
                alpha: info[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// Up to the modal-panel level an open or save panel is presented on. Widening can't mis-bind: an
    /// extra candidate turns a match into a visible rejection.
    static let windowLevels: ClosedRange<Int> = 0...Int(CGWindowLevelForKey(.modalPanelWindow))
}

public enum WindowIdentity {

    public struct Match: Sendable, Equatable {
        public let observed: Int
        public let number: CGWindowID

        public init(observed: Int, number: CGWindowID) {
            self.observed = observed
            self.number = number
        }
    }

    public struct Rejection: Sendable, Equatable {
        public let observed: Int
        public let reason: Reason

        public enum Reason: String, Sendable, Equatable {
            /// Usually the window moved between the two reads; occasionally the app reports a frame that
            /// isn't where it draws.
            case noCandidate
            case ambiguous
            /// Two AX windows matched the same entry uniquely, and nothing here can say which is right.
            case contested
        }

        public init(observed: Int, reason: Reason) {
            self.observed = observed
            self.reason = reason
        }
    }

    public struct Binding: Sendable, Equatable {
        public let matches: [Match]
        public let rejections: [Rejection]

        public init(matches: [Match], rejections: [Rejection]) {
            self.matches = matches
            self.rejections = rejections
        }
    }

    /// `tolerance` absorbs rounding between two subsystems describing one rectangle; widen it and
    /// adjacent windows match each other. Two passes, because no two observed windows may land on one
    /// entry either, which happens when a window's own entry is missing and it falls onto its neighbour's.
    public static func bind(_ observed: [ObservedWindow], to entries: [WindowListEntry],
                            tolerance: Double = Tolerance.identity) -> Binding {
        var byPid: [pid_t: [WindowListEntry]] = [:]
        for entry in entries { byPid[entry.pid, default: []].append(entry) }

        var tentative: [Int: CGWindowID] = [:]
        var rejections: [Rejection] = []
        var claimants: [CGWindowID: [Int]] = [:]

        for (index, window) in observed.enumerated() {
            var candidates = (byPid[window.pid] ?? []).filter {
                sameFrame($0.frame, window.frame, tolerance: tolerance)
            }
            // The number only narrows: it picks the window out of a panel glued to its frame, and refuses a
            // lone candidate it does not name (a stale frame landing on another window's entry).
            if let number = window.number {
                candidates = candidates.filter { $0.number == number }
            }
            // Without that answer: Safari in native full screen carries two layer-0 entries with identical
            // bounds, only one on screen. Only ever a tiebreak, so an unambiguous off-screen match (minimized,
            // or on another Space) still binds.
            if candidates.count > 1 {
                let live = candidates.filter(\.isOnScreen)
                if live.count == 1 { candidates = live }
            }
            switch candidates.count {
            case 1:
                tentative[index] = candidates[0].number
                claimants[candidates[0].number, default: []].append(index)
            case 0:
                rejections.append(Rejection(observed: index, reason: .noCandidate))
            default:
                rejections.append(Rejection(observed: index, reason: .ambiguous))
            }
        }

        for indices in claimants.values where indices.count > 1 {
            for index in indices {
                tentative[index] = nil
                rejections.append(Rejection(observed: index, reason: .contested))
            }
        }

        let matches = tentative
            .map { Match(observed: $0.key, number: $0.value) }
            .sorted { $0.observed < $1.observed }
        return Binding(matches: matches, rejections: rejections.sorted { $0.observed < $1.observed })
    }

    public struct Departure: Sendable, Equatable {
        public let id: WindowId
        public let pid: pid_t
        public let frame: Rect

        public init(id: WindowId, pid: pid_t, frame: Rect) {
            self.id = id
            self.pid = pid
            self.frame = frame
        }
    }

    public struct Succession: Sendable, Equatable {
        public let departed: WindowId
        public let arrived: Int

        public init(departed: WindowId, arrived: Int) {
            self.departed = departed
            self.arrived = arrived
        }
    }

    /// Only the frame, unique both ways as in `bind`, so one window closing as another opens isn't a
    /// succession.
    public static func succeed(departed: [Departure], arrived: [ObservedWindow], onto screens: [Rect] = [],
                               tolerance: Double = Tolerance.identity) -> (successions: [Succession],
                                                          orphaned: [WindowId]) {
        var tentative: [Int: Int] = [:]         // departure index → arrival index
        var claimants: [Int: [Int]] = [:]       // arrival index → departure indices
        var orphaned: [WindowId] = []

        for (index, departure) in departed.enumerated() {
            let landings = [departure.frame] + screens.compactMap { slid(departure.frame, into: $0) }
            let candidates = arrived.indices.filter { arrival in
                arrived[arrival].pid == departure.pid && landings.contains {
                    sameFrame(arrived[arrival].frame, $0, tolerance: tolerance)
                }
            }
            guard candidates.count == 1 else {
                orphaned.append(departure.id)
                continue
            }
            tentative[index] = candidates[0]
            claimants[candidates[0], default: []].append(index)
        }

        for (_, indices) in claimants where indices.count > 1 {
            for index in indices {
                tentative[index] = nil
                orphaned.append(departed[index].id)
            }
        }

        let successions = tentative
            .map { Succession(departed: departed[$0.key].id, arrived: $0.value) }
            .sorted { $0.departed < $1.departed }
        return (successions, orphaned.sorted())
    }

    /// Where AppKit first shows a window asked for `rect`: moved, never resized, the shortest way inside
    /// `area`.
    public static func slid(_ rect: Rect, into area: Rect) -> Rect? {
        guard rect.width <= area.width, rect.height <= area.height else { return nil }
        return Rect(x: min(max(rect.minX, area.minX), area.maxX - rect.width),
                    y: min(max(rect.minY, area.minY), area.maxY - rect.height),
                    width: rect.width, height: rect.height)
    }

    public static func sameFrame(_ a: Rect, _ b: Rect, tolerance: Double = Tolerance.identity) -> Bool {
        a.isClose(to: b, within: tolerance)
    }
}

@MainActor
public final class WindowRegistry {

    public struct Record: Sendable {
        public let id: WindowId
        public let number: CGWindowID
        public let pid: pid_t
        public let bundleId: String
        /// Elements go stale while the number doesn't, which is why identity keys on the number.
        var element: AXWindow
        /// Not truth, which `World` holds: evidence for a succession once AX stops describing the window.
        var frame: Rect

        init(id: WindowId, number: CGWindowID, pid: pid_t, bundleId: String, element: AXWindow,
             frame: Rect) {
            self.id = id
            self.number = number
            self.pid = pid
            self.bundleId = bundleId
            self.element = element
            self.frame = frame
        }
    }

    private var nextRaw: UInt64 = 1
    private var idByNumber: [CGWindowID: WindowId] = [:]
    /// Not a second identity: written and cleared in lock-step with `records`.
    private var idByElement: [AXWindow: WindowId] = [:]
    private var records: [WindowId: Record] = [:]
    /// Numbers let go of that the window server may still be showing: a closing window fades out after AX
    /// has destroyed its element. Cut from every base until the list stops carrying them.
    private var departed: Set<CGWindowID> = []

    public init() {}

    /// Idempotent by window number. `nil` for an element already bound to a different number: the join
    /// matched a stale frame onto a newer window's entry, and minting anyway would strand a column with
    /// no window behind it.
    @discardableResult
    public func adopt(_ observed: ObservedWindow, element: AXWindow,
                      number: CGWindowID) -> WindowSnapshot? {
        if let existing = idByElement[element], records[existing]?.number != number { return nil }
        departed.remove(number)     // bound again, the number is a live window's, whoever held it last
        let id: WindowId
        if let existing = idByNumber[number] {
            id = existing
        } else {
            id = WindowId(nextRaw)
            nextRaw += 1
            idByNumber[number] = id
        }
        // A re-scan's element normally compares equal to the old one, but an unequal one would leave a
        // stale key resolving notifications about the window to the wrong id.
        if let previous = records[id]?.element, previous != element { idByElement[previous] = nil }
        idByElement[element] = id
        records[id] = Record(id: id, number: number, pid: observed.pid,
                             bundleId: observed.bundleId, element: element, frame: observed.frame)
        return WindowSnapshot(
            id: id, bundleId: observed.bundleId, title: observed.title,
            role: observed.role, frame: observed.frame, isMinimized: observed.isMinimized)
    }

    /// The element moves too: a background tab accepts geometry writes and applies them to itself alone,
    /// so a stale element is placement landing on an invisible window. Refused when the new number or
    /// element already belongs to another id.
    @discardableResult
    public func rebind(_ id: WindowId, to number: CGWindowID, observed: ObservedWindow,
                       element: AXWindow) -> Bool {
        guard let old = records[id] else { return false }
        if let holder = idByNumber[number], holder != id { return false }
        if let holder = idByElement[element], holder != id { return false }

        idByNumber[old.number] = nil
        idByElement[old.element] = nil
        idByNumber[number] = id
        idByElement[element] = id
        records[id] = Record(id: id, number: number, pid: observed.pid,
                             bundleId: observed.bundleId, element: element, frame: observed.frame)
        // The entry left behind is a closed tab still fading on the successor's own rectangle, or a
        // background tab off screen — departed either way, and pruned once the list lets go of it.
        departed.remove(number)
        if old.number != number {
            departed.insert(old.number)
            onRebound?(id)
        }
        return true
    }

    /// Whatever holds a picture by id is holding one of the window the id named before.
    public var onRebound: (@MainActor (WindowId) -> Void)?

    public func record(_ id: WindowId) -> Record? { records[id] }

    public func records(ofApps pids: Set<pid_t>) -> [Record] {
        records.values.filter { pids.contains($0.pid) }.sorted { $0.id < $1.id }
    }

    public func noteFrame(_ id: WindowId, _ frame: Rect) {
        records[id]?.frame = frame
    }

    public func element(for id: WindowId) -> AXWindow? { records[id]?.element }

    public func id(forNumber number: CGWindowID) -> WindowId? { idByNumber[number] }

    func id(for element: AXWindow) -> WindowId? { idByElement[element] }

    /// The window server reuses a `CGWindowID` after a window is destroyed, so the number's mapping goes
    /// too. The number stays on as departed, since the window is still on the glass for its fade.
    public func forget(_ id: WindowId) {
        guard let record = records.removeValue(forKey: id) else { return }
        idByNumber[record.number] = nil
        idByElement[record.element] = nil
        departed.insert(record.number)
    }

    @discardableResult
    public func forget(app pid: pid_t) -> [WindowId] {
        let doomed = records.values.filter { $0.pid == pid }.map(\.id).sorted()
        for id in doomed { forget(id) }
        return doomed
    }

    public var departedNumbers: Set<CGWindowID> { departed }

    /// `listed` is the whole list, not its on-screen half: a background tab is off screen and still
    /// exists.
    public func pruneDeparted(keeping listed: Set<CGWindowID>) {
        departed.formIntersection(listed)
    }

    public var ids: [WindowId] { records.keys.sorted() }

    public var count: Int { records.count }
}
