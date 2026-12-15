import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit
import EmiraCore

// `SCContentFilter(desktopIndependentWindow:)` films a window's own surface at full size, on screen or
// not, occluded or not, which is what makes a parked window capturable at all. The base is
// `SCContentFilter(display:excludingWindows:)`, and its holes and the cover's stand-ins must be one set,
// or a window shows twice, frozen and sliding.
//
// Stills are taken one at a time, in the order asked: the window server serialises screenshots, and
// overlapping them only slows each one.
//
// ScreenCaptureKit's descriptors aren't `Sendable`, so everything derived from one content fetch shares
// an isolation region: hence free functions at file scope, where a `@MainActor` type's isolation can't
// reach, and `nonisolated(unsafe)` on a filter built at its send site and never stored.

@MainActor
public final class SCKCapturer: SurfaceCapturer {

    private let displayId: CGDirectDisplayID
    /// For the base; a window still comes back at its window's own scale.
    private let scale: CGFloat

    private struct Order {
        let requests: [CaptureRequest]
        let base: BaseRequest?
        let piece: @MainActor (CapturePiece) -> Void
        let done: @MainActor () -> Void
    }

    /// Non-empty exactly while a flush is scheduled.
    private var queued: [Order] = []

    /// Filmed alone from now on, so the retake is paid once rather than in every cover. Never pruned: a
    /// number reused by another window costs that window its sheets, never a wrong still.
    private var alone: Set<CGWindowID> = []

    public init(displayId: CGDirectDisplayID, scale: CGFloat) {
        self.displayId = displayId
        self.scale = scale
    }

    public func capture(_ requests: [CaptureRequest], base: BaseRequest?,
                        piece: @escaping @MainActor (CapturePiece) -> Void,
                        done: @escaping @MainActor () -> Void) {
        // A grab is a task, which starts once this turn is over anyway, so the rest of the turn's batches
        // can say what the base has to cut.
        if queued.isEmpty { Task { self.flush() } }
        queued.append(Order(requests: requests, base: base, piece: piece, done: done))
    }

    private func flush() {
        let orders = queued
        queued = []
        let cuts = baseCuts(orders.map { ($0.requests.map(\.number), $0.base != nil) })
        for (order, cut) in zip(orders, cuts) { run(order, cutting: cut) }
    }

    /// Only the base's holes are pooled across the turn.
    private func run(_ order: Order, cutting cut: Set<CGWindowID>) {
        let numbers = Dictionary(order.requests.map { ($0.number, $0.id) },
                                 uniquingKeysWith: { first, _ in first })
        let displayId = self.displayId
        let scale = self.scale
        let alone = self.alone
        let piece = order.piece

        var seen = Set<CGWindowID>()
        let ordered = order.requests.map(\.number).filter { seen.insert($0).inserted }

        Task {
            await grab(windows: ordered, cutting: cut, display: displayId, scale: scale,
                       alone: alone, base: order.base) { shot in
                switch shot {
                case .base(let image):
                    await piece(.base(image))
                case .window(let window):
                    let still = window.still
                    if still.needsAlone { await self.filmAlone(window.number) }
                    guard let id = numbers[window.number] else { return }
                    await piece(.window(id, CapturedSurface(
                        image: still.image, frame: window.frame, corner: still.corner,
                        isWhole: CapturedSurface.measuredWhole(of: still.image))))
                case .refused(let refusal):
                    guard let id = numbers[refusal.number],
                          let card = await self.card(for: refusal) else { return }
                    await piece(.window(id, card))
                }
            }
            order.done()
        }
    }

    private func filmAlone(_ number: CGWindowID) { alone.insert(number) }

    private func card(for refusal: Refusal) -> CapturedSurface? {
        let app = refusal.pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        return WindowCard.image(size: refusal.frame.size, scale: refusal.scale, title: refusal.title, app: app)
            .map { CapturedSurface(image: $0, frame: refusal.frame) }
    }
}

/// A batch opening a cover is grown by every batch after it until the next opens another, all before
/// it's raised, so its base cuts their windows too: a scan adopting a desktop is a batch per window.
func baseCuts(_ batches: [(numbers: [CGWindowID], opensCover: Bool)]) -> [Set<CGWindowID>] {
    var cuts = Array(repeating: Set<CGWindowID>(), count: batches.count)
    var opening: Int?
    for (index, batch) in batches.enumerated() {
        if batch.opensCover { opening = index }
        if let opening { cuts[opening].formUnion(batch.numbers) }
    }
    return cuts
}

/// `frame` is `SCWindow.frame`, already in core coordinates.
private struct Shot: Sendable {
    let number: CGWindowID
    let still: SurfaceStill
    let frame: Rect
}

private struct Refusal: Sendable {
    let number: CGWindowID
    let frame: Rect
    let scale: Double
    let title: String
    let pid: pid_t?
}

private enum Piece: Sendable {
    case window(Shot)
    case refused(Refusal)
    case base(CGImage)
}

/// One content read for the batch, `onScreenWindowsOnly` unless that misses one of `windows`: the full
/// read costs about 10 ms more, and a window the read doesn't carry is neither filmed nor cut from the
/// base.
private func grab(windows: [CGWindowID],
                  cutting cut: Set<CGWindowID>,
                  display: CGDirectDisplayID,
                  scale: CGFloat,
                  alone: Set<CGWindowID>,
                  base: BaseRequest?,
                  deliver: @Sendable (Piece) async -> Void) async {
    let wanted = Set(windows)
    var content: SCShareableContent
    do {
        content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        if !wanted.isSubset(of: Set(content.windows.map(\.windowID))) {
            content = try await SCShareableContent.excludingDesktopWindows(true,
                                                                           onScreenWindowsOnly: false)
        }
    } catch {
        // Almost always a missing grant. The caller acks either way, so delivering nothing is an answer.
        return
    }

    let byNumber = Dictionary(content.windows.map { ($0.windowID, $0) },
                              uniquingKeysWith: { first, _ in first })
    let targets = windows.compactMap { byNumber[$0] }
    let mine = ProcessInfo.processInfo.processIdentifier
    let departed = (base?.departed ?? []).union(base?.concealed ?? [])
    // AX lets a closing window go before the window server has faded it out, so the departed are cut.
    // Ours are too, or the base is filmed through our own windows. Anything above the cover's level
    // composites over it anyway; `windowLayer` is `NSWindow.level`'s number.
    let chrome = Overlay.level.rawValue
    let excluded = content.windows.filter {
        wanted.contains($0.windowID) || cut.contains($0.windowID) || departed.contains($0.windowID)
            || $0.owningApplication?.processID == mine
            || $0.windowLayer > chrome
    }
    let scDisplay = base != nil ? content.displays.first { $0.displayID == display } : nil

    // First, since the gate waits on it.
    if let scDisplay {
        nonisolated(unsafe) let filter = SCContentFilter(display: scDisplay,
                                                         excludingWindows: excluded)
        let size = (width: Int(Double(scDisplay.width) * scale),
                    height: Int(Double(scDisplay.height) * scale))
        if let image = try? await shot(filter, width: size.width, height: size.height) {
            await deliver(.base(image))
        }
    }

    // ScreenCaptureKit films a window kept out of capture as clear, so it's drawn as a card.
    let refusing = refusingCapture(targets.map(\.windowID))
    for window in targets {
        let frame = window.frame
        guard frame.width >= 1, frame.height >= 1 else { continue }
        if refusing.contains(window.windowID) {
            let scale = Double(SCContentFilter(desktopIndependentWindow: window).pointPixelScale)
            await deliver(.refused(Refusal(
                number: window.windowID,
                frame: Rect(x: Double(frame.minX), y: Double(frame.minY),
                            width: Double(frame.width), height: Double(frame.height)),
                scale: scale, title: window.title ?? "", pid: window.owningApplication?.processID)))
            continue
        }
        guard let still = await surfaceShot(of: window,
                                            carryingChildren: !alone.contains(window.windowID)) else {
            continue
        }
        let rect = Rect(x: Double(frame.minX), y: Double(frame.minY),
                        width: Double(frame.width), height: Double(frame.height))
        await deliver(.window(Shot(number: window.windowID, still: still, frame: rect)))
    }
}

/// `carryingChildren` keeps a sheet in the stand-in, retaking alone a still that holds more of the family
/// ScreenCaptureKit films with a window than its frame.
func surfaceShot(of window: SCWindow, carryingChildren: Bool = true) async -> SurfaceStill? {
    let filter = SCContentFilter(desktopIndependentWindow: window)
    return await keptStill(of: window.frame, at: Double(filter.pointPixelScale),
                           carryingChildren: carryingChildren) { withChildren in
        let configuration = SCScreenshotConfiguration()
        configuration.showsCursor = false
        configuration.dynamicRange = .sdr
        configuration.includeChildWindows = withChildren
        return try? await SCScreenshotManager.captureScreenshot(contentFilter: filter,
                                                               configuration: configuration).sdrImage
    }
}

struct SurfaceStill: Sendable {
    let image: CGImage
    /// `nil` for a still that isn't its window's frame at that scale.
    let scale: Double?
    /// The frame to the pixel, the size a window at rest is drawn at.
    let isExact: Bool
    /// At rest only at the frame to the pixel and inside no border: a window the server animates open
    /// is drawn larger than its lagging frame, inside a clear pixel, or both.
    let corner: CornerReading?
    /// Filmed with its children the window held more than its frame, and alone it did not.
    let needsAlone: Bool
}

/// A still that isn't the frame is retaken alone, and the retake kept only if it is: anything else wrong
/// (a frame read before a resize, a window still opening) is no reason to drop its sheets.
func keptStill(of frame: CGRect, at scale: Double, carryingChildren: Bool,
               take: (_ withChildren: Bool) async -> CGImage?) async -> SurfaceStill? {
    func still(_ image: CGImage, needsAlone: Bool) -> SurfaceStill {
        let pixels = CGSize(width: image.width, height: image.height)
        let fits = isSurface(pixels, of: frame, at: scale), isExact = isExactly(pixels, of: frame, at: scale)
        // Measured here, once per still, where the scale it was taken at is known for certain.
        let read = fits ? CapturedSurface.measuredCorner(of: image, scale: CGFloat(scale)) : nil
        let corner = read.map { CornerReading(radius: $0.radius, isAtRest: isExact && $0.isAtRest) }
        return SurfaceStill(image: image, scale: fits ? scale : nil, isExact: isExact, corner: corner,
                            needsAlone: needsAlone)
    }
    guard let first = await take(carryingChildren) else { return nil }
    let kept = still(first, needsAlone: false)
    guard carryingChildren, kept.scale == nil, let alone = await take(false) else { return kept }
    let retake = still(alone, needsAlone: true)
    return retake.scale != nil ? retake : kept
}

/// An opening window's lagging frame stays within `surfaceSlack`, and a still holding other windows
/// with this one doesn't.
func isSurface(_ pixels: CGSize, of frame: CGRect, at scale: Double) -> Bool {
    guard scale > 0, frame.width >= 1, frame.height >= 1 else { return false }
    let want = CGSize(width: frame.width * scale, height: frame.height * scale)
    return abs(pixels.width - want.width) <= want.width * surfaceSlack
        && abs(pixels.height - want.height) <= want.height * surfaceSlack
}

let surfaceSlack = 0.02

/// A fractional frame may round either way.
func isExactly(_ pixels: CGSize, of frame: CGRect, at scale: Double) -> Bool {
    abs(pixels.width - frame.width * scale) <= 1 && abs(pixels.height - frame.height * scale) <= 1
}

/// No cursor: a captured one would freeze mid-transition, a second pointer on screen.
private func shot(_ filter: SCContentFilter, width: Int, height: Int) async throws -> CGImage {
    let configuration = SCStreamConfiguration()
    configuration.width = width
    configuration.height = height
    configuration.showsCursor = false
    return try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                      configuration: configuration)
}
