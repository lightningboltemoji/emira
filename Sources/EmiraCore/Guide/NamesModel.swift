import Foundation

public struct GuideFace: Sendable {
    /// In points, rounded up: a cell a fraction short of its word truncates it.
    public let width: @Sendable (_ text: String, _ size: Double) -> Double
    public let lineHeight: @Sendable (_ size: Double) -> Double

    public init(width: @escaping @Sendable (_ text: String, _ size: Double) -> Double,
                lineHeight: @escaping @Sendable (_ size: Double) -> Double) {
        self.width = width
        self.lineHeight = lineHeight
    }
}

public struct NamesModel: Equatable, Sendable {

    public struct Cell: Equatable, Sendable {
        /// Truncated by the renderer where `labelRect` is narrower, which is why the count is separate.
        public let label: String
        public let count: String
        /// `0` marks an elision cell.
        public let depth: Int
        public let isFocused: Bool
        /// Panel-local; the focus fill covers all of it.
        public let rect: Rect
        /// One line box tall each, so a renderer places them and measures nothing.
        public let labelRect: Rect
        public let countRect: Rect
    }

    public let cells: [Cell]
    public let elidedLeading: Int
    public let elidedTrailing: Int
    /// In global screen coordinates; the cells are panel-local.
    public let panel: Rect
    /// Carried, so the renderer sets the row at the size it was measured at.
    public let metrics: Metrics

    public static func model(_ input: GuideInput, settings: NamesGuideSettings, face: GuideFace,
                             name: (String) -> String) -> NamesModel? {
        let size = settings.fontSize
        guard size > 0, !input.workingArea.isEmpty else { return nil }
        let columns = input.columns.filter { column in
            column.windows.contains { input.frames[$0.id] != nil }
        }
        guard !columns.isEmpty else { return nil }

        let metrics = Metrics(fontSize: size, lineHeight: face.lineHeight(size))
        let free = input.workingArea.inset(by: EdgeInsets(uniform: settings.gap))
        let room = min(min(settings.width, 1) * input.workingArea.width, free.width)
            - metrics.padding * 2
        guard room > 0 else { return nil }

        // The floor is a crowding rule only: a row that fits is never cut for it.
        var cut = elided(columns, focus: input.focus, limit: settings.maxColumns)
        var words = labels(of: cut, input: input, settings: settings, name: name)
        var wanted = words.map { metrics.cellWidth(of: $0, face: face) }
        if wanted.reduce(0, +) > room {
            cut = fitting(columns, focus: input.focus, limit: settings.maxColumns,
                          capacity: Int(room / metrics.minimumCell))
            words = labels(of: cut, input: input, settings: settings, name: name)
            wanted = words.map { metrics.cellWidth(of: $0, face: face) }
        }
        let (leading, trailing) = (cut.leading, cut.trailing)
        let granted = share(wanted, within: room)

        let row = granted.reduce(0, +)
        let panel = GuideModel.place(size: Size(width: row + metrics.padding * 2,
                                                height: metrics.cellHeight + metrics.padding * 2),
                                     within: input.workingArea, position: settings.position,
                                     gap: settings.gap)

        var x = metrics.padding
        var cells: [Cell] = []
        for (word, width) in zip(words, granted) {
            cells.append(word.cell(in: Rect(x: x, y: metrics.padding,
                                            width: width, height: metrics.cellHeight),
                                   metrics: metrics, face: face))
            x += width
        }
        return NamesModel(cells: cells, elidedLeading: leading, elidedTrailing: trailing,
                          panel: panel, metrics: metrics)
    }

    public static let ellipsis = "…"

    // What a cell says

    struct Word {
        let label: String
        let count: String
        let depth: Int
        let isFocused: Bool
    }

    /// With an elision mark at each end that lost columns, so what's off the guide is stated.
    static func labels(of cut: (shown: [GuideInput.Column], leading: Int, trailing: Int),
                       input: GuideInput, settings: NamesGuideSettings,
                       name: (String) -> String) -> [Word] {
        var words = cut.shown.map { column -> Word in
            let word = name(largest(of: column, in: input.frames))
            let depth = column.windows.count
            return Word(label: settings.lowercase ? word.lowercased() : word,
                        count: superscript(depth), depth: depth,
                        isFocused: input.focus.map { focus in
                            column.windows.contains { $0.id == focus }
                        } ?? false)
        }
        let mark = Word(label: ellipsis, count: "", depth: 0, isFocused: false)
        if cut.trailing > 0 { words.append(mark) }
        if cut.leading > 0 { words.insert(mark, at: 0) }
        return words
    }

    /// At most `capacity` cells once the elision marks are counted, which settles in three turns at
    /// most, since a cut adds at most two marks.
    static func fitting(_ columns: [GuideInput.Column], focus: WindowId?, limit: Int,
                        capacity: Int) -> (shown: [GuideInput.Column], leading: Int, trailing: Int) {
        let wanted = limit > 0 ? min(limit, columns.count) : columns.count
        var count = min(wanted, max(capacity, 1))
        while count > 1 {
            let cut = elided(columns, focus: focus, limit: count)
            let marks = (cut.leading > 0 ? 1 : 0) + (cut.trailing > 0 ? 1 : 0)
            if count + marks <= capacity { return cut }
            count -= 1
        }
        return elided(columns, focus: focus, limit: 1)
    }

    static func elided(_ columns: [GuideInput.Column], focus: WindowId?,
                       limit: Int) -> (shown: [GuideInput.Column], leading: Int, trailing: Int) {
        guard limit > 0, columns.count > limit else { return (columns, 0, 0) }
        let focused = focus.flatMap { id in
            columns.firstIndex { $0.windows.contains { $0.id == id } }
        } ?? 0
        let start = min(max(focused - limit / 2, 0), columns.count - limit)
        return (Array(columns[start..<(start + limit)]), start, columns.count - limit - start)
    }

    /// The app of the column's largest window, by area. `watch` asks this too, so a bar names a column
    /// as the guide does.
    public static func largest(of column: GuideInput.Column, in frames: [WindowId: Rect]) -> String {
        let placed = column.windows.compactMap { window in
            frames[window.id].map { (window, $0.area) }
        }
        return placed.max { $0.1 < $1.1 }?.0.bundleId ?? column.windows.first?.bundleId ?? ""
    }

    // What each cell gets of the row

    /// Max-min fair in one pass: narrowest first, and the first cell over its share settles every cell
    /// after it.
    static func share(_ wanted: [Double], within room: Double) -> [Double] {
        guard wanted.reduce(0, +) > room else { return wanted }
        var granted = wanted
        var left = room
        let narrowest = wanted.indices.sorted { wanted[$0] < wanted[$1] }
        for (rank, index) in narrowest.enumerated() {
            let equal = left / Double(narrowest.count - rank)
            guard wanted[index] > equal else {
                granted[index] = wanted[index]
                left -= wanted[index]
                continue
            }
            for crowded in narrowest[rank...] { granted[crowded] = equal }
            break
        }
        return granted
    }

    public struct Metrics: Equatable, Sendable {
        public let fontSize: Double
        public let lineHeight: Double

        public init(fontSize: Double, lineHeight: Double) {
            self.fontSize = fontSize
            self.lineHeight = lineHeight
        }

        /// Half the gutter: neighbouring cells abut, so the focus fill's edge falls halfway between two
        /// words rather than short of a strip of ribbon belonging to neither.
        public var hPad: Double { 0.6 * fontSize }
        public var vPad: Double { 0.3 * fontSize }
        /// With the end cell's half gutter, 1.1× the type size against the interior's 1.2×, so the row
        /// reads as evenly spaced right through to its ends.
        public var padding: Double { 0.5 * fontSize }

        public var cellHeight: Double { lineHeight + vPad * 2 }

        /// Under about six characters a name isn't recognisable, and dropping a column says more than
        /// crowding every one past reading.
        public var minimumText: Double { 4 * fontSize }
        public var minimumCell: Double { minimumText + hPad * 2 }

        func cellWidth(of word: Word, face: GuideFace) -> Double {
            face.width(word.label, fontSize) + face.width(word.count, fontSize) + hPad * 2
        }
    }

    public static func superscript(_ depth: Int) -> String {
        guard depth > 1 else { return "" }
        let digits = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")
        return String(depth).compactMap { $0.wholeNumberValue.map { digits[$0] } }
            .map(String.init).joined()
    }
}

extension NamesModel.Word {
    /// The count keeps its width whatever happens, so a crowded cell gives up letters of the name and
    /// still says how deep the column is.
    func cell(in rect: Rect, metrics: NamesModel.Metrics, face: GuideFace) -> NamesModel.Cell {
        let box = Rect(x: rect.minX + metrics.hPad, y: rect.minY + metrics.vPad,
                       width: max(rect.width - metrics.hPad * 2, 0), height: metrics.lineHeight)
        let counted = min(face.width(count, metrics.fontSize), box.width)
        let asked = face.width(label, metrics.fontSize)
        let written = min(asked, box.width - counted)
        let x = box.minX + max(box.width - (written + counted), 0) / 2
        return NamesModel.Cell(
            label: label, count: count, depth: depth, isFocused: isFocused, rect: rect,
            labelRect: Rect(x: x, y: box.minY, width: max(written, 0), height: box.height),
            countRect: Rect(x: x + max(written, 0), y: box.minY, width: counted, height: box.height))
    }
}
