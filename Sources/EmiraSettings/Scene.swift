import EmiraCore

public enum MockRole: String, Sendable, Equatable, CaseIterable {
    case editor, browser, terminal, chat, notes, music
}

public struct MockWindow: Sendable, Equatable {
    public let id: WindowId
    public let role: MockRole
    /// An index into `Config.heightPresets`, or `nil` for auto: a share of the column's leftover height.
    public let heightPreset: Int?

    public init(id: WindowId, role: MockRole, heightPreset: Int? = nil) {
        self.id = id
        self.role = role
        self.heightPreset = heightPreset
    }
}

public struct MockColumn: Sendable, Equatable {
    public let id: ColumnId
    public let windows: [MockWindow]
    /// An index into `Config.widthPresets`.
    public let widthPreset: Int
    /// Shadows the preset, as `ColumnLayout.widthOverride` does.
    public let widthOverride: PresetSize?

    public init(id: ColumnId, windows: [MockWindow], widthPreset: Int = 0,
                widthOverride: PresetSize? = nil) {
        self.id = id
        self.windows = windows
        self.widthPreset = widthPreset
        self.widthOverride = widthOverride
    }
}

/// In terms of the set rather than points, so a scripted path survives any display, gap or ladder.
public enum PointerAt: Sendable, Equatable {
    case window(WindowId)
    /// Fractions across and down the window.
    case inside(WindowId, x: Double, y: Double)
    /// Fractions of the working area.
    case spot(x: Double, y: Double)
}

public struct MockPointer: Sendable, Equatable {
    public enum Shape: Sendable, Equatable { case arrow, resizeEW }

    public var at: PointerAt
    public var shape: Shape
    public var isPressed: Bool
    /// The script asking to hide it; whether it hides is the draft's (`pointer.hide`).
    public var isHidden: Bool

    public init(at: PointerAt, shape: Shape = .arrow, isPressed: Bool = false,
                isHidden: Bool = false) {
        self.at = at
        self.shape = shape
        self.isPressed = isPressed
        self.isHidden = isHidden
    }
}

/// What the pointer crossing into another window does to focus **on this set**.
public enum PointerFocus: Sendable, Equatable {
    case none
    case whenConfigured
    /// A premise a take stages, so `pointer.follows-focus` has a focus change the pointer visibly caused.
    case always

    func answers(_ config: Config) -> Bool {
        switch self {
        case .none:           return false
        case .whenConfigured: return config.focusFollowsPointer
        case .always:         return true
        }
    }
}

public struct Scene: Sendable, Equatable {
    public let columns: [MockColumn]
    /// Of the set rather than the draft, so one row can show a cascade without the rest of its tab
    /// following.
    public let kind: Layout.Kind
    public let focus: WindowId
    public let hasGuide: Bool
    public let pointer: MockPointer?
    public let pointerFocus: PointerFocus
    public let floats: [MockFloat]
    /// Only for a beat whose cause is off-screen.
    public let cue: Cue?
    /// The script's request; the tick is drawn only where the geometry really is flush.
    public let asksFlush: Mark.Edge?

    public init(columns: [MockColumn], focus: WindowId, kind: Layout.Kind = .strip,
                pointer: MockPointer? = nil, pointerFocus: PointerFocus = .none,
                floats: [MockFloat] = [], cue: Cue? = nil, asksFlush: Mark.Edge? = nil,
                hasGuide: Bool = false) {
        self.columns = columns
        self.kind = kind
        self.focus = focus
        self.pointer = pointer
        self.pointerFocus = pointerFocus
        self.floats = floats
        self.cue = cue
        self.asksFlush = asksFlush
        self.hasGuide = hasGuide
    }

    /// Every mutator goes through this, so a new field can't be dropped by one copy that forgot it.
    private func with(columns: [MockColumn]? = nil, focus: WindowId? = nil,
                      kind: Layout.Kind? = nil, pointer: MockPointer? = nil, cue: Cue?? = nil,
                      asksFlush: Mark.Edge?? = nil) -> Scene {
        Scene(columns: columns ?? self.columns, focus: focus ?? self.focus, kind: kind ?? self.kind,
              pointer: pointer ?? self.pointer, pointerFocus: pointerFocus,
              floats: floats, cue: cue ?? self.cue, asksFlush: asksFlush ?? self.asksFlush,
              hasGuide: hasGuide)
    }

    public func laidOut(_ kind: Layout.Kind) -> Scene { with(kind: kind) }

    public func showing(cue: Cue?) -> Scene { with(cue: .some(cue)) }

    public func showing(flush: Mark.Edge?) -> Scene { with(asksFlush: .some(flush)) }

    public func answering(_ answer: Cue.Answer) -> Scene {
        guard var cue else { return self }
        cue.answer = answer
        return with(cue: .some(cue))
    }

    public func isFloat(_ id: WindowId) -> Bool { floats.contains { $0.window.id == id } }

    public func floatFrames(workingArea: Rect) -> [WindowId: Rect] {
        floats.reduce(into: [:]) { frames, float in
            frames[float.window.id] = float.frame(in: workingArea)
        }
    }

    /// Tiled windows, then the floats over them: the drawing order.
    public var windows: [MockWindow] { columns.flatMap(\.windows) + floats.map(\.window) }

    public func role(of id: WindowId) -> MockRole? {
        windows.first { $0.id == id }?.role
    }

    public func columnIndex(ofWindow id: WindowId) -> Int? {
        columns.firstIndex { $0.windows.contains { $0.id == id } }
    }

    public var layout: Layout {
        Layout(columns: columns.map {
            ColumnLayout(id: $0.id, windowIds: $0.windows.map(\.id), widthPreset: $0.widthPreset,
                         widthOverride: $0.widthOverride)
        }, kind: kind)
    }

    public func focusing(_ id: WindowId) -> Scene {
        with(focus: id)
    }

    public func setting(widthPreset preset: Int, ofColumn id: ColumnId) -> Scene {
        // Clears the override, as `Layout.setWidthPreset` does.
        with(columns: columns.map {
            $0.id == id ? MockColumn(id: $0.id, windows: $0.windows, widthPreset: preset) : $0
        })
    }

    public func moving(column id: ColumnId, to index: Int) -> Scene {
        guard let from = columns.firstIndex(where: { $0.id == id }) else { return self }
        let to = min(max(index, 0), columns.count - 1)
        guard to != from else { return self }
        var moved = columns
        moved.insert(moved.remove(at: from), at: to)
        return with(columns: moved)
    }

    public func setting(widthOverride width: PresetSize?, ofColumn id: ColumnId) -> Scene {
        with(columns: columns.map {
            $0.id == id ? MockColumn(id: $0.id, windows: $0.windows, widthPreset: $0.widthPreset,
                                     widthOverride: width) : $0
        })
    }

    public func setting(heightPreset preset: Int?, ofWindow id: WindowId) -> Scene {
        with(columns: columns.map { column in
            MockColumn(id: column.id,
                       windows: column.windows.map {
                           $0.id == id ? MockWindow(id: $0.id, role: $0.role, heightPreset: preset) : $0
                       },
                       widthPreset: column.widthPreset, widthOverride: column.widthOverride)
        })
    }

    /// A set with no pointer is left alone: a beat can't conjure one.
    public func moving(pointer change: (inout MockPointer) -> Void) -> Scene {
        guard var moved = pointer else { return self }
        change(&moved)
        return with(pointer: moved)
    }

    public var heightSelections: [WindowId: Int] {
        windows.reduce(into: [:]) { selections, window in
            selections[window.id] = window.heightPreset
        }
    }

    public var focusedColumn: MockColumn? {
        columns.first { $0.windows.contains { $0.id == focus } }
    }
}

extension PointerAt {
    /// `nil` for a window that has left, so a pointer aimed at nothing stays where it was.
    func point(frames: [WindowId: Rect], workingArea: Rect) -> Point? {
        switch self {
        case .window(let id):
            return frames[id]?.center
        case .inside(let id, let x, let y):
            guard let frame = frames[id] else { return nil }
            return Point(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y)
        case .spot(let x, let y):
            return Point(x: workingArea.minX + workingArea.width * x,
                         y: workingArea.minY + workingArea.height * y)
        }
    }
}
