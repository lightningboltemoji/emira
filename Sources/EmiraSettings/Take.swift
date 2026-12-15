import EmiraCore

public enum Beat: Sendable, Equatable {
    case focusLeft, focusRight
    /// The index runs on unbounded; `PresetCycle` wraps it at resolution.
    case cycleWidth
    case focus(WindowId)
    case widthPreset(Int, column: ColumnId)
    /// `nil` puts the column back on its rung.
    case widthOverride(PresetSize?, column: ColumnId)
    /// `nil` is auto. A rung rather than a step, since the ladder's length is the draft's.
    case heightPreset(Int?, window: WindowId)
    case camera(Camera)
    /// Focus untouched.
    case pointer(PointerAt, over: Double)
    /// The same travel, with focus following the cursor frame by frame, so the ring moves as it crosses
    /// the seam.
    case hover(PointerAt, over: Double)
    case cursor(MockPointer.Shape)
    case press(Bool)
    /// A request: `mouse.hide` decides.
    case hidePointer(Bool)
    case cue(Cue?)
    /// Focus emira didn't cause asks for this window; `focus.system-events` decides whether it lands.
    case systemFocus(WindowId)
    /// Three fingers drag the strip `screens` working-widths. `mouse.trackpad-scroll` decides whether
    /// it's heard and `-direction` the sign.
    case scrub(screens: Double, over: Double)
    /// The fingers come off and the strip coasts.
    case lift
    case flushMark(Mark.Edge?)
    case grow(SizeDelta)
    /// A hand on the focused column's trailing edge. The neighbours wait for `release`, as the real
    /// strip's do.
    case dragEdge(by: SizeDelta, over: Double)
    /// `layout.interactive-resize` decides whether the layout keeps the size or takes the width back.
    case release
    case moveColumn(ColumnId, to: Int)
    /// The capture round trip `animation.cover = exact` waits for before it can raise anything.
    case coverHead
    case setLayout(Layout.Kind)
}

public struct Take: Sendable, Equatable {
    public let scene: Scene
    /// Where the camera rests. Per setting, so crossing from one row to the next is a pan.
    public let camera: Camera
    public let mark: Mark?
    /// A claim that focus is part of the setting: off for pure geometry, where a ring would invent a
    /// subject for the eye.
    public let showsFocus: Bool
    /// Seconds from the start of a loop.
    public let beats: [(at: Double, beat: Beat)]
    public let period: Double

    public init(scene: Scene, camera: Camera = .wide, mark: Mark? = nil, showsFocus: Bool = true,
                beats: [(at: Double, beat: Beat)] = [], period: Double = 0) {
        self.scene = scene
        self.camera = camera
        self.mark = mark
        self.showsFocus = showsFocus
        self.beats = beats
        self.period = period
    }

    public func looking(_ camera: Camera, marking mark: Mark? = nil) -> Take {
        Take(scene: scene, camera: camera, mark: mark ?? self.mark, showsFocus: showsFocus,
             beats: beats, period: period)
    }

    /// The badge rides the first beat and is down `badgeTail` before the wrap at the latest; a loop with
    /// no room for it comes back unbadged rather than flickering.
    public func badged(_ spelling: String) -> Take {
        guard let first = beats.map(\.at).min() else { return self }
        let down = min(first + Self.badgeDwell, period - Self.badgeTail)
        guard down > first else { return self }
        let raised: [(at: Double, beat: Beat)] =
            [(first, .cue(.command(spelling))), (down, .cue(nil))]
        return Take(scene: scene, camera: camera, mark: mark, showsFocus: showsFocus,
                    beats: (beats + raised).sorted { $0.at < $1.at }, period: period)
    }

    /// Long enough to read two words, and gone before the motion it named has settled.
    static let badgeDwell: Double = 1.1

    /// Down at least this long before the wrap, so the loop is seen to finish rather than stop.
    static let badgeTail: Double = 0.3

    /// One `interval` apart with a rest at the end; beats that share a time stay together.
    public func paced(by interval: Double) -> Take {
        let times = Array(Set(beats.map(\.at))).sorted()
        let slot = Dictionary(uniqueKeysWithValues: times.enumerated().map { ($1, Double($0 + 1) * interval) })
        return Take(scene: scene, camera: camera, mark: mark, showsFocus: showsFocus,
                    beats: beats.map { (slot[$0.at] ?? $0.at, $0.beat) },
                    period: Double(times.count + 1) * interval)
    }

    public func camera(at t: Double) -> Camera {
        guard !isStatic else { return camera }
        return beats(upTo: t).reduce(camera) { standing, beat in
            if case .camera(let next) = beat.beat { return next }
            return standing
        }
    }

    public var isStatic: Bool { beats.isEmpty || period <= 0 }

    /// Pure and total in `t`, which is wrapped into one loop.
    public func scene(at t: Double) -> Scene {
        guard !isStatic else { return scene }
        return beats(upTo: t).reduce(scene) { $1.beat.applied(to: $0) }
    }

    public func beats(upTo t: Double) -> [(at: Double, beat: Beat)] {
        guard !isStatic else { return [] }
        let phase = t.truncatingRemainder(dividingBy: period)
        let wrapped = phase < 0 ? phase + period : phase
        return beats.filter { $0.at <= wrapped }
    }

    public static func == (lhs: Take, rhs: Take) -> Bool {
        lhs.scene == rhs.scene && lhs.camera == rhs.camera && lhs.mark == rhs.mark
            && lhs.showsFocus == rhs.showsFocus && lhs.period == rhs.period
            && lhs.beats.count == rhs.beats.count
            && zip(lhs.beats, rhs.beats).allSatisfy { $0.at == $1.at && $0.beat == $1.beat }
    }
}

extension Beat {
    func applied(to scene: Scene) -> Scene {
        switch self {
        case .focusLeft:
            return scene.focusing(neighbour(of: scene, by: -1))
        case .focusRight:
            return scene.focusing(neighbour(of: scene, by: +1))
        case .focus(let id):
            return scene.focusing(id)
        case .cycleWidth:
            guard let column = scene.focusedColumn else { return scene }
            return scene.setting(widthPreset: column.widthPreset + 1, ofColumn: column.id)
        case .widthPreset(let preset, let column):
            return scene.setting(widthPreset: preset, ofColumn: column)
        case .widthOverride(let width, let column):
            return scene.setting(widthOverride: width, ofColumn: column)
        case .heightPreset(let preset, let window):
            return scene.setting(heightPreset: preset, ofWindow: window)
        case .pointer(let at, _), .hover(let at, _):
            return scene.moving { $0.at = at }
        case .cursor(let shape):
            return scene.moving { $0.shape = shape }
        case .press(let down):
            return scene.moving { $0.isPressed = down }
        case .hidePointer(let hidden):
            return scene.moving { $0.isHidden = hidden }
        case .setLayout(let kind):
            return scene.laidOut(kind)
        case .cue(let cue):
            return scene.showing(cue: cue)
        case .flushMark(let showing):
            return scene.showing(flush: showing)
        case .moveColumn(let id, let index):
            return scene.moving(column: id, to: index)
        case .systemFocus, .scrub, .lift, .grow, .dragEdge, .release, .coverHead:
            // Questions for the draft, which `PreviewModel` answers.
            return scene
        case .camera:
            // Read by `Take.camera(at:)`.
            return scene
        }
    }

    var travel: Double? {
        switch self {
        case .pointer(_, let over), .hover(_, let over): return over
        default: return nil
        }
    }

    var isHover: Bool {
        if case .hover = self { return true }
        return false
    }

    var isCommandedFocus: Bool {
        switch self {
        case .focus, .focusLeft, .focusRight: return true
        default: return false
        }
    }

    /// What raises the guide, as motion does in the daemon.
    var movesTheDesktop: Bool {
        switch self {
        case .focus, .focusLeft, .focusRight, .cycleWidth, .widthPreset, .widthOverride, .heightPreset,
             .moveColumn, .grow, .scrub, .systemFocus, .dragEdge, .setLayout:
            return true
        default:
            return false
        }
    }

    private func neighbour(of scene: Scene, by step: Int) -> WindowId {
        guard let index = scene.columnIndex(ofWindow: scene.focus) else { return scene.focus }
        let next = min(max(index + step, 0), scene.columns.count - 1)
        return scene.columns[next].windows.first?.id ?? scene.focus
    }
}
