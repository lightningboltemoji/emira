import Foundation

// Every address with a strip belongs to exactly one display (`show` and `assign` keep this, and
// `reconcile` repairs it), so `monitor(of:)` is total. `focused` is stored rather than derived from
// `World.focusedWindow`: a display showing an empty workspace has no AX target, and focus must still
// be able to sit there.

/// Structure only: geometry is `World.monitors`', which observation refreshes.
public struct MonitorRecord: Sendable, Equatable, Codable {
    public let id: MonitorId
    /// In name order, and disjoint across records. Materialized, except perhaps `shown`, which a
    /// display holds by showing it.
    public fileprivate(set) var owned: [WorkspaceName]
    public fileprivate(set) var shown: WorkspaceName
}

public struct Monitors: Sendable, Equatable, Codable {

    private var records: [MonitorRecord]

    /// `nil` only with no display attached.
    public private(set) var focused: MonitorId?

    /// The workspaces while no display is attached: the launch state, and a lid close. Read and
    /// written only while `records` is empty, so never a second authority.
    private var unattached: Assignment

    /// What each departed display held, against the id it will come back as. A memory, never an
    /// authority: a survivor owns those addresses meanwhile.
    private var detached: [MonitorId: Assignment] = [:]

    struct Assignment: Sendable, Equatable, Codable {
        var owned: [WorkspaceName]
        var shown: WorkspaceName
    }

    public init(shown: WorkspaceName = .first) {
        self.records = []
        self.focused = nil
        self.unattached = Assignment(owned: [shown], shown: shown)
    }

    // What a monitor holds

    public var ids: [MonitorId] { records.map(\.id) }

    public func record(_ id: MonitorId) -> MonitorRecord? { records.first { $0.id == id } }

    public func shown(on id: MonitorId) -> WorkspaceName? { record(id)?.shown }

    public func owned(of id: MonitorId) -> [WorkspaceName] { record(id)?.owned ?? [] }

    /// The acting display's. Total, so the reducer has a workspace before the first `screensChanged`
    /// and through a lid close.
    public var shown: WorkspaceName {
        focused.flatMap { shown(on: $0) } ?? unattached.shown
    }

    public var owned: [WorkspaceName] {
        focused.map { owned(of: $0) } ?? unattached.owned
    }

    /// Where a relative ref may land: what the acting display holds, and what nobody does.
    public var reachable: [WorkspaceName] {
        let mine = Set(owned)
        return WorkspaceName.all.filter { mine.contains($0) || monitor(of: $0) == nil }
    }

    /// The acting display's first, then the rest in enumeration order.
    public var shownWorkspaces: [WorkspaceName] {
        guard !records.isEmpty else { return [unattached.shown] }
        let acting = focused.flatMap { shown(on: $0) }
        return (acting.map { [$0] } ?? []) + records.map(\.shown).filter { $0 != acting }
    }

    public func monitor(of name: WorkspaceName) -> MonitorId? {
        records.first { $0.owned.contains(name) }?.id
    }

    // Mutation

    /// Also the whole of `move-workspace-to-monitor`: handing a workspace to a display is that display
    /// showing it. `occupied` decides only what the display losing it falls back to. With no display
    /// attached it writes the unattached set, so a switch works before the first `screensChanged`.
    public mutating func show(_ name: WorkspaceName, on id: MonitorId?,
                              occupied: [WorkspaceName] = []) {
        guard let id, let index = records.firstIndex(where: { $0.id == id }) else {
            guard records.isEmpty else { return }
            unattached.shown = name
            unattached.owned = inserting(name, into: unattached.owned)
            return
        }
        claim(name, by: index)
        records[index].shown = name
        repairShown(except: index, occupied: Set(occupied))
    }

    /// Two displays trading, as when the main display moves. Not two `show`s, which would strand
    /// `donor` between them and have it fall back to a third address.
    public mutating func exchange(_ name: WorkspaceName, to id: MonitorId, with donor: MonitorId) {
        guard id != donor,
              let index = records.firstIndex(where: { $0.id == id }),
              let other = records.firstIndex(where: { $0.id == donor }),
              records[index].shown != name else { return }
        let vacated = records[index].shown
        claim(name, by: index)
        records[index].shown = name
        claim(vacated, by: other)
        records[other].shown = vacated
    }

    /// Claims a workspace a verb materialized for the acting display, unless a display already holds
    /// it: a workspace lives where it lives.
    public mutating func assign(_ name: WorkspaceName) {
        guard monitor(of: name) == nil else { return }
        guard !records.isEmpty else {
            unattached.owned = inserting(name, into: unattached.owned)
            return
        }
        let acting = records.firstIndex { $0.id == focused } ?? 0
        records[acting].owned = inserting(name, into: records[acting].owned)
    }

    public mutating func focus(_ id: MonitorId) {
        guard records.contains(where: { $0.id == id }) else { return }
        focused = id
    }

    /// The first display to arrive adopts the unattached set whole, launch address included, so a
    /// one-display boot comes out unchanged. A returning display takes back what it held: sleep, lock,
    /// clamshell and KVM switches return the same `CGDirectDisplayID`.
    public mutating func reconcile(materialized: [WorkspaceName], occupied: [WorkspaceName] = [],
                                   infos: [MonitorInfo]) {
        let arriving = infos.map(\.id)
        let known = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Read before `records` is rebuilt.
        let orphaned = records.filter { !arriving.contains($0.id) }.flatMap(\.owned)
        let wasDetached = records.isEmpty

        for record in records where !arriving.contains(record.id) {
            detached[record.id] = Assignment(owned: record.owned, shown: record.shown)
        }

        guard !arriving.isEmpty else {
            // The last display left. What the user was looking at is what a returning display shows.
            unattached = Assignment(
                owned: (orphaned + unattached.owned + materialized).sorted().deduplicated(),
                shown: focused.flatMap { known[$0] }?.shown ?? unattached.shown)
            records = []
            focused = nil
            return
        }

        records = arriving.map { known[$0] ?? MonitorRecord(id: $0, owned: [], shown: .first) }
        if focused.map(arriving.contains) != true { focused = records[0].id }

        if wasDetached {
            records[0].owned = unattached.owned
            records[0].shown = unattached.shown
        }
        unattached.owned = []

        // Unconditional: a display it dispossesses falls back through `repairShown`, as after `show`.
        // Except that the display adopting the detached desktop keeps `unattached.shown`: what the user
        // was looking at outranks what this screen was showing, or the reclaim would always win.
        for index in records.indices {
            guard let memory = detached.removeValue(forKey: records[index].id) else { continue }
            for name in memory.owned { claim(name, by: index) }
            guard !(wasDetached && index == 0) else { continue }
            records[index].shown = memory.shown
        }

        for name in orphaned where monitor(of: name) == nil {
            records[0].owned = inserting(name, into: records[0].owned)
        }

        // An address with a strip and no owner belongs to the display whose verb made it.
        let acting = records.firstIndex { $0.id == focused } ?? 0
        for name in materialized.sorted() where monitor(of: name) == nil {
            records[acting].owned = inserting(name, into: records[acting].owned)
        }

        repairShown(except: nil, occupied: Set(occupied))

        let live = Set(materialized)
        for index in records.indices {
            let shown = records[index].shown
            records[index].owned.removeAll { !live.contains($0) && $0 != shown }
        }
    }

    /// A display showing a workspace it no longer holds falls back. Can't cascade, since what it takes
    /// is on no screen. `except` is the display that just claimed, not to be walked back.
    private mutating func repairShown(except index: Int?, occupied: Set<WorkspaceName>) {
        for other in records.indices where other != index {
            guard !records[other].owned.contains(records[other].shown) else { continue }
            guard let name = fallback(for: other, occupied: occupied) else { continue }
            claim(name, by: other)
            records[other].shown = name
        }
    }

    private func fallback(for index: Int, occupied: Set<WorkspaceName>) -> WorkspaceName? {
        let from = records[index].shown
        let mine = records[index].owned
        let onScreen = Set(records.map(\.shown))
        let rungs = [
            mine.filter(occupied.contains),
            mine + WorkspaceName.all.filter { monitor(of: $0) == nil },
            WorkspaceName.all.filter { !onScreen.contains($0) },
        ]
        return rungs.lazy.compactMap { nearest(to: from, among: $0) }.first
    }

    private func nearest(to origin: WorkspaceName, among names: [WorkspaceName]) -> WorkspaceName? {
        names.min { (distance($0, origin)) < (distance($1, origin)) }
    }

    private func distance(_ name: WorkspaceName, _ origin: WorkspaceName) -> (Int, Int) {
        (abs(name.rank - origin.rank), name.rank < origin.rank ? 1 : 0)
    }

    private mutating func claim(_ name: WorkspaceName, by index: Int) {
        for other in records.indices where other != index {
            records[other].owned.removeAll { $0 == name }
        }
        unattached.owned.removeAll { $0 == name }
        records[index].owned = inserting(name, into: records[index].owned)
    }

    private func inserting(_ name: WorkspaceName, into names: [WorkspaceName]) -> [WorkspaceName] {
        guard !names.contains(name) else { return names }
        var names = names
        names.insert(name, at: names.firstIndex { $0 > name } ?? names.endIndex)
        return names
    }
}

private extension Array where Element: Equatable {
    /// At most 36 addresses, so the quadratic scan is the cheaper one.
    func deduplicated() -> [Element] {
        reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}
