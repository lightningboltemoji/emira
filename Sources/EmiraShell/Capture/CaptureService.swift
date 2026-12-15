import CoreGraphics
import Foundation
import EmiraCore

// The policy is four rules:
//
//  1. Every `capture` answers exactly once, within a deadline. The core raises on the last
//     `captureReady`, so a still that never arrives is a command that silently does nothing.
//  2. No ack leaves a head batch before its base has landed: an overlay's own fill is black.
//  3. The store is written before the acks go out: the last `captureReady` re-enters the pump
//     synchronously and comes back out as `raiseCover`, which reads the store.
//  4. Pieces reach the store in arrival order, which isn't the order they were filmed in, so each
//     carries the batch it came from.

/// In points. A reading off a window the server is animating is near its corner, and stands in until
/// one at rest arrives.
public struct CornerReading: Sendable, Equatable {
    /// Read inside whatever border the window was drawn in.
    public let radius: Double
    /// Drawn at its frame to the pixel and inside no border, not as the server animates a window.
    public let isAtRest: Bool

    public init(radius: Double, isAtRest: Bool) {
        self.radius = radius
        self.isAtRest = isAtRest
    }

    /// One at rest over one that isn't, and `first` where they're alike.
    public static func preferred(_ first: CornerReading?, _ second: CornerReading?) -> CornerReading? {
        first?.isAtRest == true || second?.isAtRest != true ? first ?? second : second
    }
}

/// `frame` is where the window actually was when filmed, which the core can only suppose.
public struct CapturedSurface: Sendable {
    public let image: CGImage
    public let frame: Rect
    /// `nil` when the pixels couldn't say.
    public let corner: CornerReading?
    /// `true` for anything nobody measured, so an unmeasured still is a usable one.
    public let isWhole: Bool

    public init(image: CGImage, frame: Rect, corner: CornerReading? = nil, isWhole: Bool = true) {
        self.image = image
        self.frame = frame
        self.corner = corner
        self.isWhole = isWhole
    }

    /// In the image's own colour space where that can host one, and in ScreenCaptureKit's layout: any
    /// other converts every pixel on each draw, tens of milliseconds for a full-screen still.
    static func context(width: Int, height: Int, drawing image: CGImage) -> CGContext? {
        [image.colorSpace, CGColorSpaceCreateDeviceRGB()].lazy.compactMap { $0 }.compactMap {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: $0, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                          | CGBitmapInfo.byteOrder32Little.rawValue)
        }.first
    }
    /// Premultiplied B,G,R,A in memory.
    static let alphaByte = 3

    /// The widest border, in pixels, the window server draws a window inside. A margin both corners share
    /// past it is unpainted or translucent window, and a corner read inside that would read short.
    static let borderLimit = 2
    /// Pixels of deficit per row or column two strips may differ by and show the same thing. Past every
    /// corner a window at rest is opaque to the last level, so this absorbs only rounding.
    static let edgeSlack = 0.1

    /// The alpha deficit of a block at each top corner, less the border both corners share, inverted
    /// from a quarter-disc's `r²(1 − π/4)`. At rest if inside no border; a square corner answers 0.
    public static func measuredCorner(of image: CGImage, scale: CGFloat) -> CornerReading? {
        guard scale > 0, image.width > 0, image.height > 0 else { return nil }
        // Comfortably past any plausible window corner, and within half the window, so its far strips
        // never reach the corner below it or beside it.
        let probe = min(96 * Int(scale.rounded()), min(image.width, image.height) / 2)
        guard probe >= 8 else { return nil }
        // Left corner, then right.
        let blocks = [0, probe - image.width].compactMap { block(ofTopCornerAt: $0, of: image, probe: probe) }
        guard blocks.count == 2 else { return nil }
        // A block not read as a corner shows a full border's worth along its edges, so the minimum is the
        // other's — which is the border a window hanging off one edge was animated inside.
        let side = min(blocks[0].side, blocks[1].side), top = min(blocks[0].top, blocks[1].top)
        let read = blocks.filter {
            $0.isCorner && $0.side - side <= edgeSlack && $0.top - top <= edgeSlack
        }
        guard let radius = read.compactMap({ $0.radius(inside: side, top) }).min() else { return nil }
        return CornerReading(radius: radius / Double(scale), isAtRest: side <= edgeSlack && top <= edgeSlack)
    }

    /// One top corner's probe block, in pixels of deficit: the whole of it, and what its far strips show.
    private struct Block {
        let probe: Int
        /// Where the far strips begin, rows down and columns in.
        let far: Int
        let deficit: Double
        /// Clear per row, across the outer `borderLimit` columns of the rows past every corner.
        let side: Double
        /// Clear per column, down the outer `borderLimit` rows of the columns past every corner.
        let top: Double
        /// Whether those strips are opaque inside their outer `borderLimit` pixels.
        let isCorner: Bool

        /// The corner's radius in pixels, read inside a border of `side` and `top`. `r²(1 − π/4)` inverted;
        /// one reaching the far strips, which are opaque, is clear somewhere a corner is not.
        func radius(inside side: Double, _ top: Double) -> Double? {
            let edge = Double(probe)
            let corner = max(0, deficit - edge * side - edge * top + side * top)
            let radius = (corner / (1 - Double.pi / 4)).squareRoot()
            return radius <= Double(far) ? radius : nil
        }
    }

    /// One top corner's block, `x` being where the image's own origin goes so that the wanted corner lands
    /// in it: `0` for the left corner, `probe − width` for the right, whose side is the block's last column.
    private static func block(ofTopCornerAt x: Int, of image: CGImage, probe: Int) -> Block? {
        // `CGBitmapContext` has no legal alpha-only format, so alpha is one byte of four.
        guard let context = context(width: probe, height: probe, drawing: image) else { return nil }
        let stride = context.bytesPerRow

        // Core Graphics draws from a bottom-left origin into a top-down buffer, so the image's top meets
        // the block's at `probe − height`. Backwards measures the bottom corner: plausible, and wrong.
        context.draw(image, in: CGRect(x: CGFloat(x), y: CGFloat(probe - image.height),
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        guard let data = context.data else { return nil }

        let bytes = data.bindMemory(to: UInt8.self, capacity: probe * stride)
        let far = probe - probe / 4, rim = min(borderLimit, probe)
        var deficit = 0, side = 0, top = 0, inside = 0
        for row in 0..<probe {
            for column in 0..<probe {
                let clear = 255 - Int(bytes[row * stride + column * 4 + alphaByte])
                guard clear > 0 else { continue }
                deficit += clear
                let fromSide = x == 0 ? column : probe - 1 - column
                if row >= far {
                    if fromSide < rim { side += clear } else { inside += clear }
                }
                if fromSide >= far {
                    if row < rim { top += clear } else { inside += clear }
                }
            }
        }
        let lines = Double(probe - far) * 255
        return Block(probe: probe, far: far, deficit: Double(deficit) / 255,
                     side: Double(side) / lines, top: Double(top) / lines,
                     isCorner: Double(inside) / lines <= edgeSlack)
    }

    /// Columns only, since the strip scrolls on one axis. Resampled, not scanned; a band has to average
    /// under one alpha level in 255 to count as unpainted, which a rounded corner never approaches. A
    /// window whose own shape leaves a clear margin reads as holed, but so does every film of it, so
    /// none loses to another. Unmeasurable answers `true`.
    public static func measuredWhole(of image: CGImage) -> Bool {
        guard image.width > 0, image.height > 0 else { return true }
        let (columns, rows) = (20, 4)
        guard let context = context(width: columns, height: rows, drawing: image) else { return true }
        let stride = context.bytesPerRow

        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        guard let data = context.data else { return true }

        let bytes = data.bindMemory(to: UInt8.self, capacity: rows * stride)
        for column in 0..<columns {
            var alpha = 0
            for row in 0..<rows { alpha += Int(bytes[row * stride + column * 4 + alphaByte]) }
            if alpha <= rows { return false }
        }
        return true
    }
}

public struct CaptureRequest: Sendable {
    public let id: WindowId
    public let number: CGWindowID

    public init(id: WindowId, number: CGWindowID) {
        self.id = id
        self.number = number
    }
}

/// Handed over as it lands. A still or base that failed simply never appears.
public enum CapturePiece: Sendable {
    case base(CGImage)
    case window(WindowId, CapturedSurface)
}

/// What a base leaves out beyond the requested windows, filming none of it: `departed`, windows
/// management has let go of that may still be fading out, and `concealed`, those under a tarp.
public struct BaseRequest: Sendable, Equatable {
    public let departed: Set<CGWindowID>
    public let concealed: Set<CGWindowID>

    public init(departed: Set<CGWindowID> = [], concealed: Set<CGWindowID> = []) {
        self.departed = departed
        self.concealed = concealed
    }
}

/// Delivers each piece as it arrives and calls `done` exactly once, on the main actor, however the
/// batch turns out, the grant missing included. Pieces stream because the window server serialises
/// screenshots, so a cover gated on the base needn't wait for the last still.
///
/// `requests` are filmed and also cut out of the base. A window straddling two displays leaves its far
/// half in the neighbouring desktop. `base` is `nil` for a batch growing a cover: a second base would
/// bake the first batch's windows, already teleported, into the desktop behind their own layers.
@MainActor
public protocol SurfaceCapturer: AnyObject {
    func capture(_ requests: [CaptureRequest], base: BaseRequest?,
                 piece: @escaping @MainActor (CapturePiece) -> Void,
                 done: @escaping @MainActor () -> Void)
}

/// `size` decides whether a kept still may stand in for the window.
public struct CaptureTarget: Sendable, Equatable {
    public let id: WindowId
    public let size: Size

    public init(id: WindowId, size: Size) {
        self.id = id
        self.size = size
    }
}

/// So a fade finishing after a newer transition started capturing can't free the newer one's pixels.
public struct CoverToken: Sendable, Equatable {
    let monitor: MonitorId
    let generation: Int
    init(_ monitor: MonitorId, _ generation: Int) {
        self.monitor = monitor
        self.generation = generation
    }
}

/// Pixels outside every cover: no base, no session, no ack, and no entitlement, since the panel holds
/// the image itself.
@MainActor
public protocol SurfaceFilmer: AnyObject {
    /// Answers exactly once; `nil` for every failure.
    func film(_ window: WindowId, on monitor: MonitorId,
              then: @escaping @MainActor (CapturedSurface?) -> Void)
}

/// One object because its writes and reads are ordered against each other (rule 3).
@MainActor
public protocol CaptureStore: AnyObject {
    /// Acks each target as `Event.captureReady` exactly once, within a bounded time; a batch opening
    /// `monitor`'s cover also takes its base. Where `CoverMode.standsIn`, a window a kept still fits is
    /// acked at once, and its own capture arrives later as `Event.captureRefreshed`.
    func capture(_ targets: [CaptureTarget], on monitor: MonitorId, feedback: EventSink)

    /// Not keyed by display: a window's capture is display-independent.
    func surface(for window: WindowId) -> CapturedSurface?

    func base(of monitor: MonitorId) -> CGImage?

    /// The stills stay alive, on screen through the fade, until the token reaches `discard`.
    func closeCover(on monitor: MonitorId) -> CoverToken

    /// Keeps any still another live cover is showing. Ignored if a newer cover on that display has
    /// claimed the stills.
    func discard(_ token: CoverToken)

    /// The whole set for `monitor`'s next cover, replacing the last. Owes no ack.
    func keep(_ targets: [CaptureTarget], on monitor: MonitorId)
}

/// Everything here precedes the raise, which is where the frame count starts.
public struct CaptureReport: Sendable {
    public let windows: Int
    public let missing: Int
    /// Cache hits at request time, not how many the cover was built from (`standing`).
    public let stoodIn: Int
    /// Stand-ins not yet overtaken by their own capture when the batch stopped owing acks.
    public let standing: Int
    /// From the request until no ack is owed: the head latency, what a keypress feels like before
    /// anything moves.
    public let gate: TimeInterval?
    /// From the request until the base lands. The gate can be no earlier, and where the mode stands in
    /// it should be barely later.
    public let base: TimeInterval?
    /// `SCShareableContent` plus the fan-out.
    public let elapsed: TimeInterval
    public let timedOut: Bool
    public let monitor: MonitorId
    /// Opened the cover and took the base, rather than grew one.
    public let isHead: Bool
}

@MainActor
public final class CaptureService: CaptureStore, SurfaceFilmer {

    /// A five-window strip on a 5K display lands near 320 ms. Past it a head batch with no base snaps,
    /// and a window still out is a hole in the cover, or a stand-in that sharpens late.
    public static let defaultDeadline: TimeInterval = 0.4

    private let registry: WindowRegistry
    /// A batch goes to the one capturer whose display its cover is over, so a still has that overlay's
    /// scale, and a window owed by two covers is filmed once for each.
    private var capturers: [MonitorId: any SurfaceCapturer]
    /// A departed display's capturer can produce no base, so its batches are resolved at once.
    public var isAttached: @MainActor (MonitorId) -> Bool = { _ in true }
    public var concealed: @MainActor () -> Set<CGWindowID> = { [] }
    private let scheduler: any DelayScheduler
    private let deadline: TimeInterval
    private let cache: SurfaceCache

    /// Read when a batch is issued, so a reload changes the next transition, not the one in the air.
    public var mode: CoverMode {
        didSet {
            guard mode != oldValue else { return }
            // `exact` names no set, so the one held would outlive the windows it was true of.
            if !mode.standsIn { kept.removeAll() }
            armRefresh()
        }
    }

    /// About the oldest a stand-in gets while the desktop is in use. A still younger than half of it is
    /// left alone.
    public static let refreshInterval: TimeInterval = 3
    public static let refreshAttention: TimeInterval = 30
    public var secondsSinceInput: @MainActor () -> TimeInterval = { 0 }
    public var onRefreshed: (@MainActor (Int, TimeInterval) -> Void)?

    private var kept: [MonitorId: [CaptureTarget]] = [:]
    private var refreshGeneration = 0

    public var onBatchResolved: (@MainActor (CaptureReport) -> Void)?

    /// Not in the cache: a base has no second lifetime.
    private var baseImages: [MonitorId: CGImage] = [:]

    private var openCovers: Set<MonitorId> = []
    private var coverGeneration: [MonitorId: Int] = [:]
    /// They gate nothing, but hold the window server.
    private var filming = 0

    private struct Pending {
        /// In scope order.
        let windows: [WindowId]
        /// They have pixels from the moment the batch is issued, so their own capture is a
        /// `captureRefreshed`, never a second ack.
        let stoodIn: Set<WindowId>
        let feedback: EventSink
        let startedAt: Date
        let isHead: Bool
        /// A batch answering after its cover was abandoned still owes its acks, but its images belong
        /// to nothing.
        let monitor: MonitorId
        let cover: Int

        var owed: Set<WindowId>
        /// Pixels that may not say so yet (rule 2), in arrival order.
        var held: [WindowId] = []
        /// A batch growing a cover starts with none owed.
        var basesOwed: Set<MonitorId>
        var repliesOwed: Int

        /// Relative to `startedAt`, each recorded once.
        var baseAt: TimeInterval?
        var gateAt: TimeInterval?
        /// What a stand-in is overtaken by.
        var refreshed: Set<WindowId> = []
        var standingAtGate = 0
    }
    /// Two can be live at once: a retarget before the cover is up starts a second batch while the first
    /// is out, and superseding the first would ack its windows with no pixels.
    private var pending: [Int: Pending] = [:]
    /// A batch the deadline settled while its capturer was still filming. Its stills still reach the
    /// store, and one that overtakes a stand-in still repaints it while the cover is up.
    private struct Trailing {
        let stoodIn: Set<WindowId>
        let feedback: EventSink
        let monitor: MonitorId
        let cover: Int
    }
    private var trailing: [Int: Trailing] = [:]
    /// Mints every batch and film in request order, which the cache uses to tell newer from older.
    private var generation = 0

    public init(registry: WindowRegistry,
                capturers: [(monitor: MonitorId, capturer: any SurfaceCapturer)],
                scheduler: any DelayScheduler,
                cache: SurfaceCache = SurfaceCache(),
                mode: CoverMode = .exact,
                deadline: TimeInterval = CaptureService.defaultDeadline) {
        self.registry = registry
        self.capturers = Dictionary(capturers.map { ($0.monitor, $0.capturer) },
                                    uniquingKeysWith: { first, _ in first })
        self.scheduler = scheduler
        self.cache = cache
        self.mode = mode
        self.deadline = deadline
        armRefresh()
    }

    public convenience init(registry: WindowRegistry,
                            monitor: MonitorId = MonitorId(1),
                            capturer: any SurfaceCapturer,
                            scheduler: any DelayScheduler,
                            cache: SurfaceCache = SurfaceCache(),
                            mode: CoverMode = .exact,
                            deadline: TimeInterval = CaptureService.defaultDeadline) {
        self.init(registry: registry, capturers: [(monitor, capturer)], scheduler: scheduler,
                  cache: cache, mode: mode, deadline: deadline)
    }

    /// A departing display's stills and base go with it, or a re-plugged id's next cover would raise
    /// onto an old desktop. A batch still in flight for it pays its acks from `finish` (rule 1).
    public func setCapturers(_ capturers: [(monitor: MonitorId, capturer: any SurfaceCapturer)]) {
        self.capturers = Dictionary(capturers.map { ($0.monitor, $0.capturer) },
                                    uniquingKeysWith: { first, _ in first })
        let live = Set(self.capturers.keys)
        kept = kept.filter { live.contains($0.key) }
        for monitor in openCovers.subtracting(live) {
            openCovers.remove(monitor)
            coverGeneration[monitor, default: 0] &+= 1   // pixels still in flight belong to nothing
            clearStore(of: monitor)
        }
    }

    public func surface(for window: WindowId) -> CapturedSurface? { cache.pinnedSurface(for: window) }

    public func base(of monitor: MonitorId) -> CGImage? { baseImages[monitor] }

    /// So a screenshot taken now delays nobody's.
    public var isIdle: Bool { pending.isEmpty && openCovers.isEmpty && filming == 0 }

    public func closeCover(on monitor: MonitorId) -> CoverToken {
        openCovers.remove(monitor)
        return CoverToken(monitor, coverGeneration[monitor] ?? 0)
    }

    public func discard(_ token: CoverToken) {
        // A new transition can open inside the fade, and by then the stills may be its.
        guard token.generation == coverGeneration[token.monitor] ?? 0 else { return }
        clearStore(of: token.monitor)
    }

    public func keep(_ targets: [CaptureTarget], on monitor: MonitorId) {
        kept[monitor] = targets
        guard cache.keepsStills else { return }
        for target in targets where cache.surface(for: target.id, at: target.size) == nil {
            film(target.id, on: monitor) { _ in }
        }
    }

    private func armRefresh() {
        refreshGeneration &+= 1
        guard mode.refreshes else { return }
        let armed = refreshGeneration
        scheduler.schedule(after: Self.refreshInterval) { [weak self] in
            guard let self, armed == refreshGeneration else { return }
            refresh(armed)
        }
    }

    private func refresh(_ armed: Int) {
        var due: [(MonitorId, WindowId)] = []
        if secondsSinceInput() < Self.refreshAttention {
            var seen = Set<WindowId>()
            for (monitor, targets) in kept.sorted(by: { $0.key < $1.key }) {
                for target in targets where seen.insert(target.id).inserted
                    && cache.age(of: target.id) ?? .infinity >= Self.refreshInterval / 2 {
                    due.append((monitor, target.id))
                }
            }
        }
        refilm(due[...], armed, startedAt: Date(), filmed: 0)
    }

    private func refilm(_ due: ArraySlice<(MonitorId, WindowId)>, _ armed: Int, startedAt: Date,
                        filmed: Int) {
        guard armed == refreshGeneration else { return }    // the mode changed under it
        guard let (monitor, id) = due.first, isIdle else {
            if filmed > 0 { onRefreshed?(filmed, Date().timeIntervalSince(startedAt)) }
            return armRefresh()
        }
        film(id, on: monitor) { [weak self] _ in
            self?.refilm(due.dropFirst(), armed, startedAt: startedAt, filmed: filmed + 1)
        }
    }

    /// For an id that now names another window.
    public func forgetStill(of window: WindowId) {
        cache.drop(window)
    }

    public func film(_ window: WindowId, on monitor: MonitorId,
                     then: @escaping @MainActor (CapturedSurface?) -> Void) {
        guard let number = registry.record(window)?.number,
              isAttached(monitor), let capturer = capturers[monitor] else { return then(nil) }
        // Minted on the batches' counter, so the newer photograph wins in the store whichever path
        // took it.
        generation &+= 1
        let mint = generation
        filming += 1
        var filmed: CapturedSurface?
        capturer.capture([CaptureRequest(id: window, number: number)], base: nil,
                         piece: { [weak self] piece in
                             guard case .window(let id, let surface) = piece, id == window else { return }
                             filmed = surface
                             // Unpinned: the panel's own layer keeps it on screen, so the store may
                             // reduce or collect it freely.
                             self?.cache.record(surface, mintedAt: mint, for: id, pinnedBy: nil)
                         },
                         done: { [weak self] in
                             self?.filming -= 1
                             then(filmed)
                         })
    }

    public func capture(_ targets: [CaptureTarget], on monitor: MonitorId, feedback: EventSink) {
        let isHead = !openCovers.contains(monitor)
        if isHead {
            coverGeneration[monitor, default: 0] &+= 1
            openCovers.insert(monitor)
            clearStore(of: monitor)
        }

        // Pinned before any ack goes out (rule 3) and before the batch is on the wire: a synchronous
        // capturer could otherwise film a window before its stand-in was claimed, and its own photograph
        // would read as a match.
        var stoodIn: Set<WindowId> = []
        if mode.standsIn {
            for target in targets where cache.surface(for: target.id, at: target.size) != nil {
                cache.pin(target.id, to: monitor)
                stoodIn.insert(target.id)
            }
        }

        generation &+= 1
        let mine = generation
        let windows = targets.map(\.id)
        let asked = isAttached(monitor) ? capturers[monitor] : nil
        pending[mine] = Pending(windows: windows, stoodIn: stoodIn, feedback: feedback,
                                startedAt: Date(), isHead: isHead, monitor: monitor,
                                cover: coverGeneration[monitor] ?? 0,
                                owed: Set(windows),
                                // Owed whether or not anyone was asked: a cover with no base isn't one.
                                basesOwed: isHead ? [monitor] : [],
                                repliesOwed: asked == nil ? 0 : 1)

        // An id the registry doesn't know is dropped from the request but still owed an ack, and
        // reaches the cover as a missing layer. A stood-in window is still filmed, since the stand-in
        // buys only the raise, but last: the window server serialises stills and the gate waits on
        // the others.
        let gating = targets.filter { !stoodIn.contains($0.id) }
        let requests = (gating + targets.filter { stoodIn.contains($0.id) }).compactMap { target in
            registry.record(target.id).map { CaptureRequest(id: target.id, number: $0.number) }
        }

        // Still through rule 2's hold. Before the batch is on the wire, so a synchronous capturer can't
        // deliver a window's own still before its stand-in is declared.
        for id in stoodIn { ready(generation: mine, id) }

        // The departed are still on the glass and filmed by nobody, and the close that let them go is
        // often what opened this cover.
        if let asked {
            let base = BaseRequest(departed: registry.departedNumbers, concealed: concealed())
            asked.capture(requests, base: isHead ? base : nil,
                          piece: { [weak self] piece in
                              self?.receive(generation: mine, from: monitor, piece: piece)
                          },
                          done: { [weak self] in self?.replied(generation: mine) })
        } else {
            // Nobody to ask can ever answer, so it's resolved now rather than at the deadline.
            finish(generation: mine, timedOut: false)
        }
        scheduler.schedule(after: deadline) { [weak self] in
            self?.finish(generation: mine, timedOut: true)
        }
    }

    private func replied(generation: Int) {
        guard var batch = pending[generation] else { trailing[generation] = nil; return }
        batch.repliesOwed -= 1
        pending[generation] = batch
        guard batch.repliesOwed <= 0 else { return }
        finish(generation: generation, timedOut: false)
    }

    private func receive(generation: Int, from monitor: MonitorId, piece: CapturePiece) {
        let batch = pending[generation]
        let late = batch == nil ? trailing[generation] : nil
        // A cover can be abandoned or superseded while a slow batch is out. Its acks are still owed,
        // but its entitlement to paint ends.
        let isCurrent = batch.map { isLive($0.monitor, $0.cover) }
            ?? late.map { isLive($0.monitor, $0.cover) } ?? false

        // Stored before either guard below: a piece arriving late or for a superseded cover was still
        // paid for. A film the store declines (overtaken, or holed) overtakes no stand-in and asks for
        // no repaint.
        var stored = false
        if case .window(let id, let surface) = piece {
            stored = cache.record(surface, mintedAt: generation, for: id,
                                  pinnedBy: isCurrent ? monitor : nil)
        }

        guard let batch else {
            // Settled by the deadline, but a stand-in overtaken now is still on the cover. A late base
            // is dropped: its batch either had one or abandoned the cover.
            if let late, isCurrent, stored, case .window(let id, _) = piece, late.stoodIn.contains(id) {
                late.feedback(.captureRefreshed(id))
            }
            return
        }

        switch piece {
        case .base(let image):
            // Stored before the release below (rule 3).
            if isCurrent { baseImages[monitor] = image }
            pending[generation]?.basesOwed.remove(monitor)
            if pending[generation]?.basesOwed.isEmpty == true {
                pending[generation]?.baseAt = Date().timeIntervalSince(batch.startedAt)
            }
            release(generation: generation)

        case .window(let id, _):
            if isCurrent, stored { pending[generation]?.refreshed.insert(id) }
            // Before the `stored` gate, never behind it: rule 1 is owed whatever the store decided.
            guard batch.stoodIn.contains(id) else { return ready(generation: generation, id) }
            // A stand-in has spent its `captureReady`, so this asks for a repaint. Only once that ack
            // has gone out: before it there's no layer, and the raise finds these pixels in the store.
            guard isCurrent, stored, pending[generation]?.owed.contains(id) == false else { return }
            batch.feedback(.captureRefreshed(id))
        }
    }

    /// Holding doesn't clear `owed`, which `finish` pays from when a base never lands, so the hold list
    /// is what dedupes a piece delivered twice.
    private func ready(generation: Int, _ id: WindowId) {
        guard var batch = pending[generation], batch.owed.contains(id) else { return }
        guard batch.basesOwed.isEmpty else {
            if !batch.held.contains(id) { batch.held.append(id) }
            pending[generation] = batch
            return
        }
        batch.owed.remove(id)
        pending[generation] = batch
        noteGate(generation)
        batch.feedback(.captureReady(id))
    }

    private func release(generation: Int) {
        guard var batch = pending[generation], batch.basesOwed.isEmpty else { return }
        let held = batch.held
        batch.held.removeAll()
        batch.owed.subtract(held)
        pending[generation] = batch
        noteGate(generation)
        for id in held { batch.feedback(.captureReady(id)) }
    }

    /// Before the acks go out: the last re-enters the pump synchronously and comes back out as the
    /// raise, so measuring after would time the raise itself.
    private func noteGate(_ generation: Int) {
        guard var batch = pending[generation], batch.gateAt == nil, batch.owed.isEmpty else { return }
        batch.gateAt = Date().timeIntervalSince(batch.startedAt)
        batch.standingAtGate = batch.stoodIn.subtracting(batch.refreshed).count
        pending[generation] = batch
    }

    /// Idempotent by generation, which keeps "exactly once" true when the deadline and the capturer
    /// both fire.
    private func finish(generation: Int, timedOut: Bool) {
        guard let batch = pending.removeValue(forKey: generation) else { return }
        let isCurrent = batch.cover == coverGeneration[batch.monitor] ?? 0
        if batch.repliesOwed > 0 {
            trailing[generation] = Trailing(stoodIn: batch.stoodIn, feedback: batch.feedback,
                                            monitor: batch.monitor, cover: batch.cover)
        }

        onBatchResolved?(CaptureReport(
            windows: batch.windows.count,
            missing: batch.windows.filter { cache.pinnedSurface(for: $0) == nil }.count,
            stoodIn: batch.stoodIn.count,
            standing: batch.standingAtGate,
            gate: batch.gateAt,
            base: batch.baseAt,
            elapsed: Date().timeIntervalSince(batch.startedAt),
            timedOut: timedOut,
            monitor: batch.monitor,
            isHead: batch.isHead))

        // No base: acking would raise onto the overlay's black fill. The core abandons this cover before
        // anything has moved, and the held acks die with it.
        if batch.isHead, isCurrent, !batch.basesOwed.isEmpty {
            openCovers.remove(batch.monitor)    // no cover raised there; the next scroll starts fresh
            clearStore(of: batch.monitor)
            batch.feedback(.coverUnavailable(batch.monitor))
            return
        }

        // Whatever never arrived is acked anyway (rule 1), held acks included.
        for window in batch.windows where batch.owed.contains(window) {
            batch.feedback(.captureReady(window))
        }
    }

    /// Closed counts as gone: a still landing after `closeCover` would otherwise stay pinned at full
    /// resolution past the `discard` meant to release it.
    private func isLive(_ monitor: MonitorId, _ cover: Int) -> Bool {
        cover == coverGeneration[monitor] ?? 0 && openCovers.contains(monitor)
    }

    /// Every cover passes through here on its way down, which is why the release is here and not in
    /// `discard`.
    private func clearStore(of monitor: MonitorId) {
        cache.unpin(monitor)
        baseImages[monitor] = nil
    }

    public func forgetKeptStills() {
        cache.removeAll()
        kept.removeAll()
    }
}
