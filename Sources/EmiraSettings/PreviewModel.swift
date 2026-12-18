import Foundation
import EmiraConfig
import EmiraCore

// The scroll offset is a fold over the beats rather than a function of the final set: `offsetToReveal`
// is relative to where the strip already is, as it is in the reducer.

public enum Travel: Sendable, Equatable {
    case springs
    case hand
    case glide
}

public struct PreviewState: Sendable, Equatable {
    public let scene: Scene
    public let workingArea: Rect
    public let scrollOffset: Double
    public let frames: [WindowId: Rect]
    public let pointer: Point?
    public let isPointerShown: Bool
    public let guides: [GuideFrame]
    public let camera: Camera
    public let mark: Mark.Drawn?
    public let showsFocus: Bool
    public let travel: Travel
    /// A pause owed before anything moves: `animation.cover = exact` paying for a capture.
    public let head: Double
    public let raised: WindowId?

    public var focus: WindowId { scene.focus }

    public var panels: [GuideStyle: Rect] {
        guides.reduce(into: [:]) { panels, guide in panels[guide.style] = guide.panel }
    }

    public func guide(_ style: GuideStyle) -> GuideFrame? {
        guides.first { $0.style == style }
    }

    public var focusFrame: Rect? { frames[scene.focus] }

    /// Off the frames rather than the layout, so a column mid-resize is the one on screen.
    public var focusedColumnFrame: Rect? {
        guard let column = scene.focusedColumn else { return nil }
        return column.windows.compactMap { frames[$0.id] }
            .reduce(Rect?.none) { union, frame in union.map { $0.union(frame) } ?? frame }
    }

    /// The gap between the focused window and one stacked against it, or `nil` for a column of one.
    public var stackSeam: Rect? {
        guard let column = scene.focusedColumn, let window = frames[scene.focus] else { return nil }
        let stack = column.windows.compactMap { frames[$0.id] }.sorted { $0.minY < $1.minY }
        let pairs = Array(zip(stack, stack.dropFirst()))
        guard let (upper, lower) = pairs.first(where: { $0.0 == window || $0.1 == window })
            ?? pairs.first else { return nil }
        return Rect(x: upper.minX, y: upper.maxY,
                    width: upper.width, height: lower.minY - upper.maxY)
    }
}

public enum PreviewModel {

    /// With no display: a preview has no world to correct and nothing parked.
    public static func metrics(for config: Config, workingArea: Rect) -> LayoutMetrics {
        LayoutMetrics(config: config, display: nil, workingArea: workingArea)
    }

    public static func state(of take: Take, at t: Double,
                             config: Config, workingArea: Rect) -> PreviewState {
        let metrics = metrics(for: config, workingArea: workingArea)
        var scene = take.scene
        var offset = framedOffset(scene, config: config, metrics: metrics, from: 0)
        // Whether the hand last moved focus, which is what `except-hover` asks.
        var focusIsTheHands = false
        // Only a `hover` leaves focus answering the hand, and only until the next commanded focus change.
        var hand: Hand?
        var hoverIsLive = false
        // While one is live the offset is the hand's and focus framing is off: a reveal would fight the
        // fingers.
        var scrub: Scrub?
        // Overrides one column's width without touching the layout, so the neighbours stay put.
        var drag: Drag?
        // Where a warp or a released edge put the pointer, until the script moves it. A cursor pinned to
        // an edge whose width is taken back would be dragged home with it.
        var parked: Point?
        var travel = Travel.springs
        var head: Double = 0
        var raisedAt: Double?
        let phase = take.isStatic ? 0 : wrapped(t, into: take.period)

        // Run at every beat as well as at the end, since later beats see the fold: a command back to a
        // window a hover already left is a focus change.
        func answerHover(at instant: Double) {
            guard hoverIsLive, scene.pointerFocus.answers(config) else { return }
            guard let under = window(under: handPoint(of: scene, offset: offset, metrics: metrics,
                                                      hand: hand, phase: instant),
                                     of: scene, offset: offset, metrics: metrics),
                  under != scene.focus else { return }
            scene = scene.focusing(under)
            focusIsTheHands = true
            offset = framedOffset(scene, config: config, metrics: metrics, from: offset)
            parked = warp(after: scene, config: config, offset: offset, metrics: metrics,
                          from: handPoint(of: scene, offset: offset, metrics: metrics,
                                          hand: hand, phase: instant),
                          pointerCaused: true) ?? parked
        }

        for (at, beat) in take.beats(upTo: t) {
            answerHover(at: at)
            let focused = scene.focus
            if let over = beat.travel {
                hand = Hand(from: parked
                                ?? handPoint(of: scene, offset: offset, metrics: metrics,
                                             hand: hand, phase: at),
                            at: at, over: over)
                parked = nil
                hoverIsLive = beat.isHover
            } else if beat.isCommandedFocus {
                hoverIsLive = false
                focusIsTheHands = false
            }
            if beat.movesTheDesktop { raisedAt = at }
            scene = beat.applied(to: scene)
            switch beat {
            case .systemFocus(let id):
                let admitted = admits(id, of: scene, config: config, offset: offset, metrics: metrics)
                scene = scene.answering(admitted ? .taken : .declined)
                if admitted {
                    scene = scene.focusing(id)
                    hoverIsLive = false
                    focusIsTheHands = false
                }

            case .scrub(let screens, let over):
                guard config.trackpadScroll.isLive else {
                    scene = scene.answering(.declined)
                    break
                }
                let reach = screens * metrics.contentArea.width
                    * config.trackpadScrollDirection.sign
                scrub = Scrub(from: offset, to: offset + reach, at: at, over: over)

            case .lift:
                guard let live = scrub else { break }
                offset = restingOffset(after: live, of: scene, config: config, metrics: metrics)
                scrub = nil
                travel = .glide

            case .grow(let delta):
                scene = grown(scene, by: delta, config: config, metrics: metrics, offset: offset)

            case .dragEdge(let by, let over):
                guard let column = scene.focusedColumn,
                      let width = scene.layout.resolvedWidth(ofColumn: column.id, metrics: metrics)
                else { break }
                drag = Drag(column: column.id, from: width,
                            by: by.resolved(available: metrics.contentArea.width),
                            at: at, over: over)

            case .coverHead:
                head = config.coverMode == .exact ? coverHead : 0

            case .release:
                guard let live = drag else { break }
                // Read before the adoption, so both rungs leave the hand where the hand got to.
                parked = releasePoint(of: live, scene: scene, offset: offset, metrics: metrics)
                if config.interactiveResize {
                    let width = live.width(at: min(phase, live.at + live.over))
                    scene = scene.setting(widthOverride: metrics.widthExtent.proportion(of: width),
                                          ofColumn: live.column)
                }
                drag = nil

            default:
                break
            }
            // A hand on the strip owns the offset outright.
            if scrub == nil, travel != .glide {
                offset = framedOffset(scene, config: config, metrics: metrics, from: offset)
            }
            if scene.focus != focused {
                parked = warp(after: scene, config: config, offset: offset, metrics: metrics,
                              from: parked ?? handPoint(of: scene, offset: offset, metrics: metrics,
                                                        hand: hand, phase: at),
                              pointerCaused: focusIsTheHands) ?? parked
            }
        }

        if let scrub {
            let progress = min(max((phase - scrub.at) / max(scrub.over, 1e-9), 0), 1)
            offset = scrub.from + (scrub.to - scrub.from) * progress
            travel = .hand
        }

        // Off the hand's position rather than the drawn one, or `force` recentring the cursor would
        // decide which window it had crossed into.
        answerHover(at: phase)

        // Heights only now, since no scroll target reads a height rung.
        var frames = layoutFrames(of: scene, offset: offset, metrics: metrics)
        if let drag {
            frames = dragged(frames, by: drag, of: scene, phase: phase)
            travel = .hand
        }

        return PreviewState(scene: scene, workingArea: workingArea,
                            scrollOffset: offset, frames: frames,
                            pointer: drag.map { $0.cursor(of: scene, frames: frames, phase: phase) }
                                ?? parked
                                ?? handPoint(of: scene, offset: offset, metrics: metrics,
                                             hand: hand, phase: phase),
                            isPointerShown: scene.pointer.map {
                                !($0.isHidden && config.hidesPointer)
                            } ?? false,
                            guides: GuideFrame.all(showing: raised(scene, raisedAt: raisedAt,
                                                                   phase: phase, config: config,
                                                                   isStatic: take.isStatic),
                                                   config: config, scene: scene,
                                                   workingArea: workingArea, frames: frames),
                            camera: take.camera(at: t),
                            mark: mark(of: take, scene: scene, config: config, metrics: metrics,
                                       offset: offset),
                            showsFocus: take.showsFocus,
                            travel: travel, head: head,
                            raised: drag.flatMap { live in
                                scene.columns.first { $0.id == live.column }?.windows.first?.id
                            })
    }

    /// Each guide on its own `duration`, as the daemon arms them. A static take, with nothing to move,
    /// keeps them up.
    private static func raised(_ scene: Scene, raisedAt: Double?, phase: Double,
                               config: Config, isStatic: Bool) -> [GuideStyle] {
        guard scene.hasGuide else { return [] }
        guard let raisedAt else { return isStatic ? config.guide.enabledStyles : [] }
        return config.guide.enabledStyles.filter {
            phase - raisedAt <= config.guide.table(of: $0).duration
        }
    }

    /// One capture round trip: long enough to read as a wait rather than a stutter.
    public static let coverHead: Double = 0.35

    private struct Drag {
        let column: ColumnId
        let from: Double
        let by: Double
        let at: Double
        let over: Double

        func width(at phase: Double) -> Double {
            let progress = min(max((phase - at) / max(over, 1e-9), 0), 1)
            return max(from + by * progress, 1)
        }

        func cursor(of scene: Scene, frames: [WindowId: Rect], phase: Double) -> Point? {
            guard let column = scene.columns.first(where: { $0.id == self.column }),
                  let window = column.windows.first, let frame = frames[window.id] else { return nil }
            return Point(x: frame.maxX, y: frame.minY + frame.height * dragGrip)
        }
    }

    /// A fraction of the window's height. Public because a take aims the hand at it: a few points off
    /// and the cursor jumps sideways on the press.
    public static let dragGrip: Double = 0.45

    /// Off the layout the drag was made against rather than the frames it produced, so the answer is
    /// the same whether or not the width is adopted.
    private static func releasePoint(of drag: Drag, scene: Scene, offset: Double,
                                     metrics: LayoutMetrics) -> Point? {
        let frames = layoutFrames(of: scene, offset: offset, metrics: metrics)
        guard let column = scene.columns.first(where: { $0.id == drag.column }),
              let window = column.windows.first, let frame = frames[window.id] else { return nil }
        return Point(x: frame.minX + drag.width(at: drag.at + drag.over),
                     y: frame.minY + frame.height * dragGrip)
    }

    private static func dragged(_ frames: [WindowId: Rect], by drag: Drag, of scene: Scene,
                                phase: Double) -> [WindowId: Rect] {
        guard let column = scene.columns.first(where: { $0.id == drag.column }) else { return frames }
        let width = drag.width(at: phase)
        var moved = frames
        for window in column.windows {
            guard let frame = frames[window.id] else { continue }
            moved[window.id] = Rect(x: frame.minX, y: frame.minY,
                                    width: width, height: frame.height)
        }
        return moved
    }

    private struct Scrub {
        let from: Double
        let to: Double
        let at: Double
        let over: Double
    }

    private static func restingOffset(after scrub: Scrub, of scene: Scene, config: Config,
                                      metrics: LayoutMetrics) -> Double {
        let coasted = scrub.to + coast * metrics.contentArea.width
            * config.trackpadScrollDirection.sign
        let clamped = scene.layout.clampScrollOffset(coasted, metrics: metrics)
        guard config.trackpadScroll == .magnet else { return clamped }
        return scene.layout.magnetScrollOffset(nearest: clamped, metrics: metrics,
                                               centered: config.centerFocusedColumn)
    }

    /// In screens, so a `free` rest lands plainly between two column edges.
    private static let coast: Double = 0.18

    private static func grown(_ scene: Scene, by delta: SizeDelta, config: Config,
                              metrics: LayoutMetrics, offset: Double) -> Scene {
        guard let column = scene.focusedColumn else { return scene }
        let layout = scene.layout
        let available = metrics.contentArea.width
        let from = layout.resolvedWidth(ofColumn: column.id, metrics: metrics) ?? 0
        var travel = delta.resolved(available: available)
        if config.resizeDetent,
           let notch = layout.resizeDetent(ofColumn: column.id, growing: travel > 0, metrics: metrics,
                                           offset: offset, centered: config.centerFocusedColumn) {
            travel = min(travel, notch)
        }
        let width = min(max(from + travel, 1), available)
        return scene.setting(widthOverride: metrics.widthExtent.proportion(of: width),
                             ofColumn: column.id)
    }

    private static func mark(of take: Take, scene: Scene, config: Config, metrics: LayoutMetrics,
                             offset: Double) -> Mark.Drawn? {
        if let edge = scene.asksFlush,
           isFlush(on: edge, of: scene, offset: offset, metrics: metrics) {
            return .flush(Mark.flushTick(on: edge, contentArea: metrics.contentArea))
        }
        return take.mark
            .map { .gutter($0.band(workingArea: metrics.workingArea, gaps: config.outerGaps)) }
    }

    private static func isFlush(on edge: Mark.Edge, of scene: Scene, offset: Double,
                                metrics: LayoutMetrics) -> Bool {
        let area = metrics.contentArea
        let strip = scene.layout.strip(metrics: metrics)
        let against = edge == .right ? area.maxX : area.minX
        for i in 0..<strip.count {
            let left = area.minX + strip.leftEdge(of: i) - offset
            for candidate in [left, left + strip.columnWidths[i]] where abs(candidate - against) < 0.5 {
                // The strip's own start against the viewport's start is the resting arrangement rather
                // than an arrival, and it is true before anything has moved.
                if edge == .left, i == 0, candidate == left, offset == 0 { continue }
                return true
            }
        }
        return false
    }

    public static func state(of scene: Scene, config: Config, workingArea: Rect) -> PreviewState {
        state(of: Take(scene: scene), at: 0, config: config, workingArea: workingArea)
    }

    /// `from` is in screen points: a hand doesn't move with the strip.
    private struct Hand {
        let from: Point?
        let at: Double
        let over: Double
    }

    /// The script alone, with `follows-focus` ignored.
    private static func handPoint(of scene: Scene, offset: Double, metrics: LayoutMetrics,
                                  hand: Hand?, phase: Double) -> Point? {
        let frames = layoutFrames(of: scene, offset: offset, metrics: metrics)
        guard let to = scene.pointer?.at.point(frames: frames, workingArea: metrics.workingArea) else {
            return nil
        }
        guard let hand, let from = hand.from, hand.over > 0 else { return to }
        let progress = min(max((phase - hand.at) / hand.over, 0), 1)
        guard progress < 1 else { return to }
        return arc(from: from, to: to, progress: reach(progress))
    }

    /// Minimum jerk, `10p³ − 15p⁴ + 6p⁵`: zero velocity and acceleration at both ends, where a constant
    /// speed sets off and stops dead within a frame.
    static func reach(_ progress: Double) -> Double {
        let p = min(max(progress, 0), 1)
        return p * p * p * (10 + p * (-15 + 6 * p))
    }

    private static func warp(after scene: Scene, config: Config, offset: Double,
                             metrics: LayoutMetrics, from: Point?, pointerCaused: Bool) -> Point? {
        let mode = config.pointerFollowsFocus
        guard mode.warps(pointerCaused: pointerCaused) else { return nil }
        // Clamped into the working area, as the reducer clamps it, so a half-revealed column takes the
        // pointer to the part of itself on screen.
        let frames = layoutFrames(of: scene, offset: offset, metrics: metrics)
        guard let focused = frames[scene.focus]?.intersection(metrics.workingArea) else { return nil }
        guard let from else { return focused.center }
        guard mode.recentres || !focused.contains(from) else { return nil }
        return focused.center
    }

    /// Bowed a little, as a hand moves. Handed the eased progress, so `reach` alone decides the pace
    /// along the path.
    private static func arc(from: Point, to: Point, progress p: Double) -> Point {
        let dx = to.x - from.x, dy = to.y - from.y
        let distance = (dx * dx + dy * dy).squareRoot()
        let straight = Point(x: from.x + dx * p, y: from.y + dy * p)
        guard distance > 1 else { return straight }
        // Perpendicular, and the sign that bows *upwards* for a rightward move — the way a hand swings.
        let bow = sin(p * Double.pi) * min(distance * bowFraction, maximumBow)
        return Point(x: straight.x + (dy / distance) * bow, y: straight.y - (dx / distance) * bow)
    }

    private static let bowFraction: Double = 0.10

    /// The swing is the wrist's, not the distance's: unbounded, a travel back along a window's edge
    /// would leave it by fifty points.
    private static let maximumBow: Double = 18

    private static func window(under cursor: Point?, of scene: Scene, offset: Double,
                               metrics: LayoutMetrics) -> WindowId? {
        guard let cursor else { return nil }
        let frames = layoutFrames(of: scene, offset: offset, metrics: metrics)
        // Layout order, so a stack is read top to bottom exactly as `World.window(at:)` reads one.
        return scene.windows.first { frames[$0.id]?.contains(cursor) == true }?.id
    }

    private static func layoutFrames(of scene: Scene, offset: Double,
                                     metrics: LayoutMetrics) -> [WindowId: Rect] {
        var placed = metrics
        placed.heightSelections = scene.heightSelections
        return scene.layout.naturalFrames(scrollOffset: offset, metrics: placed)
            .merging(scene.floatFrames(workingArea: metrics.workingArea)) { _, float in float }
    }

    private static func admits(_ id: WindowId, of scene: Scene, config: Config,
                               offset: Double, metrics: LayoutMetrics) -> Bool {
        switch config.systemFocusEvents {
        case .respect:
            return true
        case .onScreen:
            return isOnScreen(id, of: scene, offset: offset, metrics: metrics)
        case .ignore:
            return isOnScreen(id, of: scene, offset: offset, metrics: metrics) && scene.isFloat(id)
        }
    }

    private static func isOnScreen(_ id: WindowId, of scene: Scene, offset: Double,
                                   metrics: LayoutMetrics) -> Bool {
        guard let frame = layoutFrames(of: scene, offset: offset, metrics: metrics)[id] else {
            return false
        }
        return frame.intersection(metrics.workingArea) != nil
    }

    private static func wrapped(_ t: Double, into period: Double) -> Double {
        guard period > 0 else { return 0 }
        let phase = t.truncatingRemainder(dividingBy: period)
        return phase < 0 ? phase + period : phase
    }

    private static func framedOffset(_ scene: Scene, config: Config,
                                     metrics: LayoutMetrics, from offset: Double) -> Double {
        scene.layout.scrollOffsetToFrame(window: scene.focus, from: offset,
                                         metrics: metrics,
                                         center: config.centerFocusedColumn) ?? offset
    }
}
