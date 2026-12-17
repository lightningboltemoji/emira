import CoreGraphics
import Foundation
import EmiraCore

@MainActor
public protocol StackProbe: AnyObject {
    /// Answers exactly once. Any window but ours above `window` and overlapping `frame` covers it, and
    /// so does any of `others` wherever it stands. `false` for a window the registry no longer knows,
    /// and for a failed read: a picture held up forever is worse than the frame it would save.
    func isCovered(_ window: WindowId, within frame: Rect, orBy others: Set<WindowId>,
                   then: @escaping @MainActor (Bool) -> Void)

    /// The managed windows over each of `windows` where they overlap it, front first. A window the
    /// reading doesn't show is left out; `nil` for a failed read.
    func windowsOver(_ windows: Set<WindowId>,
                     then: @escaping @MainActor ([WindowId: [WindowId]]?) -> Void)
}

@MainActor
public final class CGStackProbe: StackProbe {

    private let registry: WindowRegistry
    /// The read can block for as long as another app's animation runs.
    private let inspector = DispatchQueue(label: "xyz.emira.hoist.stack", qos: .userInitiated)

    public init(registry: WindowRegistry) {
        self.registry = registry
    }

    public func isCovered(_ window: WindowId, within frame: Rect, orBy others: Set<WindowId>,
                          then: @escaping @MainActor (Bool) -> Void) {
        guard let record = registry.record(window) else { return then(false) }
        let number = record.number
        let owner = record.pid
        let named = Set(others.compactMap { registry.record($0)?.number })
        let mine = ProcessInfo.processInfo.processIdentifier
        inspector.async {
            let covered = Self.isCovered(number, within: frame, orBy: named, ignoring: mine,
                                         owner: owner)
            Task { @MainActor in then(covered) }
        }
    }

    public func windowsOver(_ windows: Set<WindowId>,
                            then: @escaping @MainActor ([WindowId: [WindowId]]?) -> Void) {
        let numbers = Dictionary(windows.compactMap { id in registry.record(id).map { ($0.number, id) } },
                                 uniquingKeysWith: { first, _ in first })
        guard !numbers.isEmpty else { return then([:]) }
        let targets = Set(numbers.keys)
        let mine = ProcessInfo.processInfo.processIdentifier
        let registry = registry
        inspector.async {
            let read = Self.onScreen(ignoring: mine).map { Self.over(targets, in: $0) }
            Task { @MainActor in
                guard let read else { return then(nil) }
                // Named on the main actor, where the registry is.
                then(Dictionary(uniqueKeysWithValues: read.compactMap { number, over in
                    numbers[number].map { ($0, over.compactMap { registry.id(forNumber: $0) }) }
                }))
            }
        }
    }

    /// Front first, the order `.optionAll` doesn't keep.
    nonisolated static func onScreen(ignoring mine: pid_t) -> [WindowListEntry]? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        return raw.compactMap { info in
            guard let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != mine,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return WindowListEntry(number: number, pid: pid,
                                   frame: Rect(x: Double(rect.minX), y: Double(rect.minY),
                                               width: Double(rect.width), height: Double(rect.height)),
                                   alpha: info[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// `list` and each answer are front first.
    nonisolated static func over(_ targets: Set<CGWindowID>,
                                 in list: [WindowListEntry]) -> [CGWindowID: [CGWindowID]] {
        var over: [CGWindowID: [CGWindowID]] = [:]
        var above: [WindowListEntry] = []
        for entry in list where entry.isDrawn {
            if targets.contains(entry.number) {
                over[entry.number] = above.filter { $0.frame.intersects(entry.frame) }.map(\.number)
            }
            above.append(entry)
        }
        return over
    }

    /// Layer 0 only, which drops the Dock and the menu bar, and never ours: the hoist's own panel, the
    /// cover and the guides are above it by construction.
    /// An unnamed window of `owner`'s own is its app's stacking, which bringing the app forward doesn't
    /// change: a drawer's dialog stands over it by design.
    nonisolated static func isCovered(_ number: CGWindowID, within frame: Rect,
                                      orBy named: Set<CGWindowID>, ignoring mine: pid_t,
                                      owner: pid_t? = nil) -> Bool {
        let options: CGWindowListOption = [.optionOnScreenAboveWindow, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, number) as? [[String: Any]] else {
            return false
        }
        return raw.contains { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  info[kCGWindowOwnerPID as String] as? pid_t != mine
            else { return false }
            if let above = info[kCGWindowNumber as String] as? CGWindowID, named.contains(above) {
                return true
            }
            if let owner, info[kCGWindowOwnerPID as String] as? pid_t == owner { return false }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return false }
            return Rect(x: Double(rect.minX), y: Double(rect.minY),
                        width: Double(rect.width), height: Double(rect.height)).intersects(frame)
        }
    }
}
