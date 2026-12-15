import CoreGraphics
import Foundation
import EmiraCore

// Nothing is invalidated when a window dies: `WindowId`s are never reused, so a dead window's
// photograph is unreachable rather than wrong, and the budget collects it.

@MainActor
public final class SurfaceCache {

    /// On a 2× display, one stored pixel per 2×2 points: a stand-in keeps its layout and loses its
    /// text, between unrecognisable and believable.
    public nonisolated static let ratio = 0.25

    /// A backstop, not a working limit: at this ratio a full-screen 2× window is under 2 MB.
    public static let defaultBudget = 48 << 20

    private struct Photo {
        var surface: CapturedSurface
        /// Orders every film the session has taken: arrival order isn't film order, and a one-shot
        /// still carries no time of its own.
        var mint: Int
        /// Empty means nothing is showing it, so it's a stand-in and the budget may collect it.
        var pins: Set<MonitorId> = []
        /// Reducing twice would fade a window that's never filmed again to nothing, a transition at a
        /// time.
        var isReduced = false
        /// Outside the budget until its reduction lands, or stand-ins would be evicted to make room for
        /// pixels about to shrink sixteenfold.
        var isReducing = false
        var takenAt: Date
    }

    private let budget: Int
    private var photos: [WindowId: Photo] = [:]
    /// Oldest taken first, not least used: the photograph read most is the one most likely stale.
    private var order: [WindowId] = []
    /// Unpinned photographs only: counting a live cover's own would evict every stand-in to make room
    /// for pixels already on screen.
    private var bytes = 0
    /// Outside `photos`, so nothing that drops a photograph drops its reading.
    private var corners: [WindowId: (corner: CornerReading, mint: Int)] = [:]

    private let reducer: Reducer

    /// Off, the last cover to let a photograph go forgets it instead of reducing it.
    public var keepsStills: Bool

    public init(budget: Int = SurfaceCache.defaultBudget, keepsStills: Bool = false,
                reducer: Reducer = .detached, now: @escaping @MainActor () -> Date = Date.init) {
        self.budget = budget
        self.keepsStills = keepsStills
        self.reducer = reducer
        self.now = now
    }

    /// Long enough to bounce focus between two columns, which films each whole as it leaves and holed as
    /// it returns; short enough that a window not seen whole again stops standing in with old pixels.
    public static let wholeShelfLife: TimeInterval = 5

    private let now: @MainActor () -> Date

    // The writes

    /// The entitlement is unconditional; the pixels are taken only where they're newer and no worse than
    /// those held. Answers whether the pixels were taken, which says a stand-in has been overtaken.
    @discardableResult
    public func record(_ surface: CapturedSurface, mintedAt mint: Int, for id: WindowId,
                       pinnedBy monitor: MonitorId?) -> Bool {
        if let corner = surface.corner, Self.outranks(corner, mint, corners[id]) {
            corners[id] = (corner, mint)
        }
        let held = photos[id]
        guard mint > held?.mint ?? .min else {
            // Overtaken, but this cover may still paint what's held.
            if let monitor { pin(id, to: monitor) }
            return false
        }
        if !surface.isWhole, let held, held.surface.isWhole,
           now().timeIntervalSince(held.takenAt) < Self.wholeShelfLife,
           Self.sameSize(held.surface.frame.size, surface.frame.size) {
            // Newer but holed, so the whole one held stands, while it's recent: past that it's content
            // the window has stopped showing, a call's video minutes old.
            if let monitor { pin(id, to: monitor) }
            return false
        }
        var pins = held?.pins ?? []
        if let monitor { pins.insert(monitor) }
        if !pins.isEmpty {
            store(Photo(surface: surface, mint: mint, pins: pins, takenAt: now()), for: id)
            return true
        }
        // Nothing may paint it at capture resolution, so it's reduced, and one too small to reduce isn't
        // stored at all.
        guard keepsStills, Self.reducedSize(of: surface.image) != nil else { return false }
        store(Photo(surface: surface, mint: mint, isReducing: true, takenAt: now()), for: id)
        reduce(id)
        return true
    }

    /// Doesn't write: raising a cover over a photograph isn't a film of it.
    public func pin(_ id: WindowId, to monitor: MonitorId) {
        guard var photo = photos[id] else { return }
        bytes -= Self.budgeted(photo)
        photo.pins.insert(monitor)
        photo.isReducing = false            // on screen at full size again; a reduction in flight is moot
        photos[id] = photo
    }

    /// The release is synchronous, since the next head batch reads the store a line later; the
    /// reduction lands when it lands.
    public func unpin(_ monitor: MonitorId) {
        for (id, held) in photos where held.pins.contains(monitor) {
            var photo = held
            photo.pins.remove(monitor)
            guard photo.pins.isEmpty else { photos[id] = photo; continue }
            guard keepsStills else { forget(id); continue }
            photo.isReducing = !photo.isReduced && Self.reducedSize(of: photo.surface.image) != nil
            photos[id] = photo
            bytes += Self.budgeted(photo)
            if photo.isReducing { reduce(id) }
        }
        evict()
    }

    // The reads

    /// Its `frame` carries the old origin, which isn't a position: a cover places every layer from the
    /// core's geometry in the transaction it raises in.
    public func surface(for id: WindowId, at size: Size) -> CapturedSurface? {
        guard let photo = photos[id], Self.sameSize(photo.surface.frame.size, size) else { return nil }
        return photo.surface
    }

    private static func sameSize(_ a: Size, _ b: Size) -> Bool {
        a.isClose(to: b, within: Tolerance.still)
    }

    /// For an id that now names another window. The corner reading stays: it's a fact about the
    /// window's chrome, and is read again anyway.
    public func drop(_ id: WindowId) { forget(id) }

    /// Gated: the cover builds a layer for every window the store answers for, and would paint an
    /// unmatched photograph where the base should show through.
    public func pinnedSurface(for id: WindowId) -> CapturedSurface? {
        guard let photo = photos[id], !photo.pins.isEmpty else { return nil }
        return photo.surface
    }

    /// For a guide's preview, where the trade reverses: a stand-in mustn't pass for the window, but in a
    /// minimap a hole is the visible fault.
    public func anySurface(for id: WindowId) -> CapturedSurface? { photos[id]?.surface }

    public func age(of id: WindowId) -> TimeInterval? {
        photos[id].map { now().timeIntervalSince($0.takenAt) }
    }

    public func corner(of id: WindowId) -> CornerReading? { corners[id]?.corner }

    /// At rest outranks animating whatever the batches, so a later opening can't undo it; alike, the
    /// newer batch wins, by its own mint, since the photograph it was read off may be long gone.
    private static func outranks(_ corner: CornerReading, _ mint: Int,
                                 _ held: (corner: CornerReading, mint: Int)?) -> Bool {
        guard let held else { return true }
        guard corner.isAtRest == held.corner.isAtRest else { return corner.isAtRest }
        return mint > held.mint
    }

    /// A live cover's own stay: `Event.screensChanged` takes those down itself.
    public func removeAll() {
        photos = photos.filter { !$0.value.pins.isEmpty }
        order = order.filter { photos[$0] != nil }
        bytes = 0
    }

    public var byteCount: Int { bytes }

    public var count: Int { photos.count }

    // Housekeeping

    private func store(_ photo: Photo, for id: WindowId) {
        if let previous = photos[id] {
            bytes -= Self.budgeted(previous)
            order.removeAll { $0 == id }
        }
        photos[id] = photo
        order.append(id)
        bytes += Self.budgeted(photo)
        evict()
    }

    private func forget(_ id: WindowId) {
        guard let photo = photos.removeValue(forKey: id) else { return }
        bytes -= Self.budgeted(photo)
        order.removeAll { $0 == id }
    }

    private func reduce(_ id: WindowId) {
        guard let photo = photos[id] else { return }
        let mint = photo.mint
        reducer.run(photo.surface) { [weak self] small in self?.land(small, for: id, mint: mint) }
    }

    /// Taken only by the film it was made from while that's still released. A failed reduction leaves
    /// the photograph as it is, marked so it's never tried again.
    private func land(_ small: CapturedSurface?, for id: WindowId, mint: Int) {
        guard var photo = photos[id], photo.mint == mint, photo.isReducing else { return }
        photo.isReducing = false
        photo.isReduced = true
        if let small { photo.surface = small }
        photos[id] = photo
        bytes += Self.budgeted(photo)
        evict()
    }

    /// A pinned photograph is never evicted: it's on screen, and comes down with its cover anyway.
    private func evict() {
        var index = 0
        while bytes > budget, index < order.count {
            let id = order[index]
            guard photos[id]?.pins.isEmpty == true else { index += 1; continue }
            forget(id)                                  // …which takes it out of `order` at `index`
        }
    }

    /// `nil` if the pixels couldn't be redrawn: a miss costs latency, never accuracy. The corner is
    /// carried rather than re-read at the wrong scale, and alpha kept: `.stretch` derives its shadow from
    /// it.
    public nonisolated static func reduced(_ surface: CapturedSurface,
                                           by ratio: Double = SurfaceCache.ratio) -> CapturedSurface? {
        let image = surface.image
        guard let (width, height) = reducedSize(of: image, by: ratio) else { return nil }

        // A space `CGBitmapContext` refuses (indexed, or a pattern) is worth a colour shift in a stand-in.
        guard let context = CapturedSurface.context(width: width, height: height, drawing: image) else { return nil }

        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let reduced = context.makeImage() else { return nil }
        // Scaling down moves no hole in or out, so `isWhole` is carried too.
        return CapturedSurface(image: reduced, frame: surface.frame, corner: surface.corner,
                               isWhole: surface.isWhole)
    }

    private nonisolated static func reducedSize(of image: CGImage,
                                                by ratio: Double = SurfaceCache.ratio) -> (Int, Int)? {
        let width = max(1, Int((Double(image.width) * ratio).rounded()))
        let height = max(1, Int((Double(image.height) * ratio).rounded()))
        guard width < image.width, height < image.height else { return nil }
        return (width, height)
    }

    private static func byteCount(_ surface: CapturedSurface) -> Int {
        surface.image.height * surface.image.bytesPerRow
    }

    private static func budgeted(_ photo: Photo) -> Int {
        photo.pins.isEmpty && !photo.isReducing ? byteCount(photo.surface) : 0
    }
}

public struct Reducer: Sendable {
    let run: @MainActor @Sendable (CapturedSurface,
                                   @escaping @MainActor @Sendable (CapturedSurface?) -> Void) -> Void

    /// A 5K still's draw costs tens of milliseconds, and releases land at the end of every fade, where
    /// the next keypress's head batch wants the main thread.
    public static let detached = Reducer { surface, done in
        Task.detached(priority: .utility) {
            let small = SurfaceCache.reduced(surface)
            await done(small)
        }
    }

    public static let inline = Reducer { surface, done in done(SurfaceCache.reduced(surface)) }
}
