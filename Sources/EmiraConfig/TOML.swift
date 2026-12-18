import Foundation

/// Indices into the text that was parsed, meaningless against any other string.
struct TOMLSpan: Equatable {
    /// Its trailing comment and the whitespace around it excluded.
    let value: Range<String.Index>
    /// The last segment of the key expression, quoting and all: the earlier segments name the table,
    /// and changing those would move the line rather than rename it.
    let key: Range<String.Index>
    /// Its trailing comment included, its terminator not. A multi-line string or array is one statement
    /// over several lines.
    let statement: Range<String.Index>
}

public struct TOMLValue: Equatable {
    /// Integer and float apart, as the spec has them: a `Double` can't hold every `Int64`.
    enum Payload: Equatable {
        case bool(Bool)
        case integer(Int64)
        case float(Double)
        case string(String)
        case dateTime(String)
        case array([TOMLValue])
        /// A `TOMLTable`, so one reading of the redefinition rules covers `{ a = { }, a.b = 1 }` and
        /// `[a]` twice alike.
        indirect case table(TOMLTable)
    }

    /// Inert on anything but a string.
    enum Quoting: Equatable {
        case basic
        case literal
    }

    let payload: Payload
    let quoting: Quoting
    let line: Int
    /// `nil` on a value built to be written.
    let span: TOMLSpan?

    init(payload: Payload, quoting: Quoting = .basic, line: Int, span: TOMLSpan? = nil) {
        self.payload = payload
        self.quoting = quoting
        self.line = line
        self.span = span
    }

    var kindName: String {
        switch payload {
        case .bool:     return "a boolean"
        case .integer:  return "a number"
        case .float:    return "a number"
        case .string:   return "a string"
        case .dateTime: return "a date"
        case .array:    return "an array"
        case .table:    return "a table"
        }
    }

    var asDouble: Double? {
        switch payload {
        case .integer(let value): return Double(value)
        case .float(let value):   return value
        default:                  return nil
        }
    }
}

struct TOMLTable: Equatable {

    /// The redefinition rules turn on it: a declared table can't be declared again, but one that exists
    /// only because a deeper header needed it can.
    enum Origin: Equatable {
        /// The document, or one `[[array]]` element read as a table of its own.
        case root
        case header
        /// Made by `[a.b]`, which says only that `a` exists.
        case implicit
        /// Made by `a.b = 1`, which closes `a` to any later header.
        case dotted
        /// Closed to everything: nothing later may add to it.
        case inline
    }

    enum Entry: Equatable {
        case value(TOMLValue)
        case table(TOMLTable)
        case array([TOMLTable])
    }

    private(set) var origin: Origin = .root
    private(set) var line = 0
    /// Its header and every key line under it, where a new key is inserted. Only a table the file
    /// declared has one.
    private(set) var extent: Range<String.Index>?
    /// Whether the schema has said it knows this header. Marked rather than removed, because a table the
    /// schema knows may still hold a key it doesn't.
    private var accepted = false
    private(set) var entries: [String: Entry] = [:]

    init(origin: Origin = .root, line: Int = 0, extent: Range<String.Index>? = nil) {
        self.origin = origin
        self.line = line
        self.extent = extent
    }

    /// This table as an inline one would be written. Sorted by name, because a table carries no order
    /// of its own and the same value has to spell the same way twice.
    var spelled: String {
        let pairs = entries.sorted { $0.key < $1.key }.map { name, entry -> String in
            let value: String
            switch entry {
            case .value(let v):        value = v.spelled
            case .table(let child):    value = child.spelled
            case .array(let elements): value = "[" + elements.map(\.spelled).joined(separator: ", ") + "]"
            }
            return TOMLTable.spell(key: name) + " = " + value
        }
        return pairs.isEmpty ? "{}" : "{ " + pairs.joined(separator: ", ") + " }"
    }

    // Walking
    //
    // Every reader and writer goes through these two, so a path through an array of tables always
    // means its last element, the rule `[a.b]` after `[[a]]` turns on.

    private func table(at path: ArraySlice<String>) -> TOMLTable? {
        guard let name = path.first else { return self }
        switch entries[name] {
        case .table(let child):    return child.table(at: path.dropFirst())
        case .array(let elements): return elements.last?.table(at: path.dropFirst())
        default:                   return nil
        }
    }

    /// `nil`, without running `body`, when the path doesn't lead to a table.
    @discardableResult
    private mutating func withTable<T>(at path: ArraySlice<String>,
                                       _ body: (inout TOMLTable) throws -> T) rethrows -> T? {
        guard let name = path.first else { return try body(&self) }
        switch entries[name] {
        case .table(var child):
            defer { entries[name] = .table(child) }
            return try child.withTable(at: path.dropFirst(), body)
        case .array(var elements):
            guard !elements.isEmpty else { return nil }
            defer { entries[name] = .array(elements) }
            return try elements[elements.count - 1].withTable(at: path.dropFirst(), body)
        default:
            return nil
        }
    }

    private static func segments(_ path: String) -> [String] {
        path.split(separator: ".").map(String.init)
    }

    // Reading

    func value(at path: String) -> TOMLValue? {
        var names = Self.segments(path)
        guard let last = names.popLast(), let parent = table(at: names[...]),
              case .value(let value)? = parent.entries[last] else { return nil }
        return value
    }

    mutating func take(_ path: String) -> TOMLValue? {
        var names = Self.segments(path)
        guard let last = names.popLast() else { return nil }
        return withTable(at: names[...]) { parent -> TOMLValue? in
            guard case .value(let value)? = parent.entries[last] else { return nil }
            parent.entries.removeValue(forKey: last)
            return value
        } ?? nil
    }

    /// Taking a key doesn't accept its table: a header may be declared with nothing under it.
    mutating func acceptTable(_ path: String) {
        withTable(at: Self.segments(path)[...]) { $0.accepted = true }
    }

    /// Earliest line first. A subtable's keys come back dotted and the subtable stays, since a
    /// `[keys.sub]` header is still one the schema never asked for.
    mutating func takeAll(under prefix: String) -> [(key: String, value: TOMLValue)] {
        let taken = withTable(at: Self.segments(prefix)[...]) { $0.drainValues(under: "") } ?? []
        return taken.sorted { ($0.value.line, $0.key) < ($1.value.line, $1.key) }
    }

    private mutating func drainValues(under prefix: String) -> [(key: String, value: TOMLValue)] {
        var taken: [(key: String, value: TOMLValue)] = []
        for (name, entry) in entries {
            let path = prefix.isEmpty ? name : prefix + "." + name
            switch entry {
            case .value(let value):
                taken.append((path, value))
                entries.removeValue(forKey: name)
            case .table(var child):
                taken += child.drainValues(under: path)
                entries[name] = .table(child)
            case .array:
                continue
            }
        }
        return taken
    }

    mutating func takeArray(of prefix: String) -> [(line: Int, table: TOMLTable)]? {
        var names = Self.segments(prefix)
        guard let last = names.popLast() else { return nil }
        return withTable(at: names[...]) { parent -> [(line: Int, table: TOMLTable)]? in
            guard case .array(let elements)? = parent.entries[last] else { return nil }
            parent.entries.removeValue(forKey: last)
            return elements.map { (line: $0.line, table: $0) }
        } ?? nil
    }

    /// Keys and headers the schema never took, earliest first, so a diagnostic names the first mistake.
    var leftovers: [(key: String, line: Int)] {
        var found: [(key: String, line: Int)] = []
        collectLeftovers(under: "", into: &found)
        return found.sorted { ($0.line, $0.key) < ($1.line, $1.key) }
    }

    private func collectLeftovers(under prefix: String, into found: inout [(key: String, line: Int)]) {
        for (name, entry) in entries {
            let path = prefix.isEmpty ? name : prefix + "." + name
            switch entry {
            case .value(let value):
                found.append((path, value.line))
            case .table(let child):
                // Only a table the file *wrote* is a mistake on its own. One that exists because a
                // deeper header or a dotted key needed it has no line of its own to point at.
                if child.origin == .header, !child.accepted { found.append((path, child.line)) }
                child.collectLeftovers(under: path, into: &found)
            case .array(let elements):
                for element in elements {
                    found.append((path, element.line))
                    element.collectLeftovers(under: path, into: &found)
                }
            }
        }
    }

    // Where things were written

    func span(of path: String) -> TOMLSpan? {
        value(at: path)?.span
    }

    func line(of path: String) -> Int? {
        value(at: path)?.line
    }

    /// As spelled, earliest line first, and only those directly under `path`.
    func names(under path: String) -> [String] {
        guard let table = table(at: Self.segments(path)[...]) else { return [] }
        let found: [(name: String, line: Int)] = table.entries.compactMap { name, entry in
            guard case .value(let value) = entry else { return nil }
            return (name, value.line)
        }
        return found.sorted { ($0.line, $0.name) < ($1.line, $1.name) }.map(\.name)
    }

    func extent(of path: [String]) -> Range<String.Index>? {
        table(at: path[...])?.extent
    }

    /// The tables `path` walks through, shallowest first, as far as they exist.
    func tables(along path: [String]) -> [TOMLTable] {
        var found: [TOMLTable] = []
        for depth in path.indices {
            guard let table = table(at: path[...depth]) else { break }
            found.append(table)
        }
        return found
    }

    /// The end of the last statement written under no header: the document's own run, which has no
    /// extent since nothing opens it.
    var topLevelEnd: String.Index? {
        var latest: String.Index?
        for entry in entries.values {
            let end: String.Index?
            switch entry {
            case .value(let value):
                end = value.span?.statement.upperBound
            case .table(let child) where child.origin == .dotted:
                end = child.topLevelEnd
            default:
                end = nil
            }
            if let end, latest.map({ end > $0 }) ?? true { latest = end }
        }
        return latest
    }

    /// The end of the last header block written for this table or any table under it, wherever in the
    /// file that block is.
    var blockEnd: String.Index? {
        var latest = extent?.upperBound
        func consider(_ end: String.Index?) {
            guard let end else { return }
            if latest.map({ end > $0 }) ?? true { latest = end }
        }
        for entry in entries.values {
            switch entry {
            case .value:               continue
            case .table(let child):    consider(child.blockEnd)
            case .array(let elements): for element in elements { consider(element.blockEnd) }
            }
        }
        return latest
    }

    var firstHeaderStart: String.Index? {
        var earliest: String.Index?
        collectExtents { start in
            if earliest.map({ start < $0 }) ?? true { earliest = start }
        }
        return earliest
    }

    private func collectExtents(_ visit: (String.Index) -> Void) {
        if let extent { visit(extent.lowerBound) }
        for entry in entries.values {
            switch entry {
            case .value:               continue
            case .table(let child):    child.collectExtents(visit)
            case .array(let elements): for element in elements { element.collectExtents(visit) }
            }
        }
    }

    // Building

    mutating func openTable(_ path: [String], line: Int, extent: Range<String.Index>) throws {
        var names = path
        let last = names.removeLast()
        let key = path.joined(separator: ".")
        try makePath(names[...], line: line, origin: .implicit, reporting: key)

        let opened: Void? = try withTable(at: names[...]) { parent in
            switch parent.entries[last] {
            case nil:
                parent.entries[last] = .table(TOMLTable(origin: .header, line: line, extent: extent))
            // `[a.b.c]` before `[a]` is the one redefinition TOML allows: the first only said that `a`
            // exists, and the second is where it is written down.
            case .table(var child) where child.origin == .implicit:
                child.origin = .header
                child.line = line
                child.extent = extent
                parent.entries[last] = .table(child)
            default:
                throw ConfigSyntaxError.duplicateKey(line: line, key: key)
            }
        }
        guard opened != nil else { throw ConfigSyntaxError.duplicateKey(line: line, key: key) }
    }

    mutating func openElement(_ path: [String], line: Int, extent: Range<String.Index>) throws {
        var names = path
        let last = names.removeLast()
        let key = path.joined(separator: ".")
        try makePath(names[...], line: line, origin: .implicit, reporting: key)

        let opened: Void? = try withTable(at: names[...]) { parent in
            let element = TOMLTable(origin: .root, line: line, extent: extent)
            switch parent.entries[last] {
            case nil:
                parent.entries[last] = .array([element])
            case .array(var elements):
                elements.append(element)
                parent.entries[last] = .array(elements)
            default:
                throw ConfigSyntaxError.duplicateKey(line: line, key: key)
            }
        }
        guard opened != nil else { throw ConfigSyntaxError.duplicateKey(line: line, key: key) }
    }

    /// Only `names` is a dotted key: `current` is the header already open, and walking into it isn't
    /// what TOML forbids a dotted key to do.
    mutating func set(_ names: [String], under current: [String], to value: TOMLValue,
                      line: Int, reporting key: String) throws {
        var path = names
        let last = path.removeLast()

        // An inline table written as a whole statement is a table, not a value standing in one — so
        // the schema reaches `a.b` whether the file said `a = { b = 1 }` or `[a]` and `b = 1`.
        let entry: Entry
        if case .table(let contents) = value.payload {
            entry = .table(contents)
        } else {
            entry = .value(value)
        }

        let written: Void? = try withTable(at: current[...]) { table in
            try table.makePath(path[...], line: line, origin: .dotted, reporting: key)
            let placed: Void? = try table.withTable(at: path[...]) { parent in
                guard parent.entries[last] == nil else {
                    throw ConfigSyntaxError.duplicateKey(line: line, key: key)
                }
                parent.entries[last] = entry
            }
            guard placed != nil else { throw ConfigSyntaxError.duplicateKey(line: line, key: key) }
        }
        guard written != nil else { throw ConfigSyntaxError.duplicateKey(line: line, key: key) }
    }

    /// A header implies the tables on its path, and a dotted key defines them.
    private mutating func makePath(_ path: ArraySlice<String>, line: Int, origin: Origin,
                                   reporting key: String) throws {
        guard let name = path.first else { return }
        switch entries[name] {
        case nil:
            entries[name] = .table(TOMLTable(origin: origin, line: line))
        case .table(let child):
            // A dotted key may not reach into a table the file declared, and nothing may reach into an
            // inline one. A header *may* pass through a table a dotted key made — `apple.color = "red"`
            // then `[fruit.apple.texture]` is legal, and only `[fruit.apple]` itself is not, which is
            // the final segment's business rather than this walk's.
            let clash = (origin == .dotted && child.origin == .header) || child.origin == .inline
            guard !clash else { throw ConfigSyntaxError.duplicateKey(line: line, key: key) }
        // A header path may run on through an array of tables, into its last element. A dotted key may
        // not: it would be redefining the array.
        case .array where origin == .implicit:
            break
        default:
            throw ConfigSyntaxError.duplicateKey(line: line, key: key)
        }
        try withTable(at: path.prefix(1)) { child in
            try child.makePath(path.dropFirst(), line: line, origin: origin, reporting: key)
        }
    }

    mutating func extend(_ path: [String], over statement: Range<String.Index>) {
        withTable(at: path[...]) { table in
            guard let extent = table.extent else { return }
            table.extent = extent.lowerBound..<statement.upperBound
        }
    }
}
extension TOMLTable {

    static func parse(_ text: String) throws -> TOMLTable {
        var table = TOMLTable()
        var scanner = TOMLScanner(text)
        var current: [String] = []

        while true {
            try scanner.skipBlanks()
            guard !scanner.isAtEnd else { break }
            let line = scanner.line
            let start = scanner.index

            if scanner.peek == "[" {
                let (path, isElement) = try scanner.header()
                let extent = try scanner.endOfStatement(from: start, line: line, after: "a table header")
                if isElement {
                    try table.openElement(path, line: line, extent: extent)
                } else {
                    try table.openTable(path, line: line, extent: extent)
                }
                current = path
                continue
            }

            let (names, keySpan) = try scanner.keyPath()
            scanner.skipSpaces()
            guard scanner.take("=") else {
                throw ConfigSyntaxError.syntax(line: line, message: "expected 'key = value'")
            }
            scanner.skipSpaces()
            guard !scanner.isAtEnd, !scanner.atNewline else {
                throw ConfigSyntaxError.syntax(line: line, message: "missing value after '='")
            }
            let valueStart = scanner.index
            let (payload, quoting) = try scanner.value()
            let valueSpan = valueStart..<scanner.index
            let statement = try scanner.endOfStatement(from: start, line: line, after: "a value")

            let value = TOMLValue(payload: payload, quoting: quoting, line: line,
                                  span: TOMLSpan(value: valueSpan, key: keySpan, statement: statement))
            try table.set(names, under: current, to: value, line: line,
                          reporting: (current + names).joined(separator: "."))
            table.extend(current, over: statement)
        }
        return table
    }
}

extension TOMLTable {
    /// The reader's own predicate, so emira can't write a key it would refuse to read back.
    static func spell(key segment: String) -> String {
        segment.isEmpty || !segment.unicodeScalars.allSatisfy(TOMLScanner.isBareKey)
            ? TOMLValue.spell(segment, quoting: .basic)
            : segment
    }
}

extension TOMLValue {
    /// Also how a value is shown outside the file: it's the spelling a user can type back.
    public var spelled: String {
        switch payload {
        case .bool(let flag):      return flag ? "true" : "false"
        case .integer(let value):  return String(value)
        // `String(Double)` always writes a `.` or an `e`, which is what keeps a float a float: `1.0`
        // read back as `1` would be an integer, a different type for the same line.
        case .float(let value):    return String(value)
        case .string(let text):    return Self.spell(text, quoting: quoting)
        case .dateTime(let text):  return text
        case .array(let elements): return "[" + elements.map(\.spelled).joined(separator: ", ") + "]"
        case .table(let contents): return contents.spelled
        }
    }

    /// `8`, not `8.0`, as far as a `Double` still counts by ones.
    static func spell(_ number: Double) -> String {
        guard number == number.rounded(), abs(number) < 1e15 else { return String(number) }
        return String(Int64(number))
    }

    /// Falls back to `"…"` where a literal can't carry the text: `'…'` has no escape for its own quote,
    /// nor for a newline or any other control character.
    static func spell(_ text: String, quoting: Quoting) -> String {
        let unspellable = text.unicodeScalars.contains { $0 == "'" || isControl($0) }
        if quoting == .literal, !unspellable { return "'" + text + "'" }

        // Per scalar rather than per character: Swift reads `"\r\n"` as one grapheme, and a raw one
        // left in the middle of a line would split the line in two the next time the file is read.
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"":     escaped += #"\""#
            case "\\":     escaped += #"\\"#
            case "\u{08}": escaped += #"\b"#
            case "\t":     escaped += #"\t"#
            case "\n":     escaped += #"\n"#
            case "\u{0C}": escaped += #"\f"#
            case "\r":     escaped += #"\r"#
            // Everything else the grammar refuses raw has no shorthand, and `\u` is what it has
            // instead — without this the writer emits a file the reader is right to reject.
            case _ where isControl(scalar):
                escaped += String(format: #"\u%04X"#, scalar.value)
            default:       escaped.unicodeScalars.append(scalar)
            }
        }
        return "\"" + escaped + "\""
    }

    /// Must agree with the reader's: tab is content, and every other C0 control and delete is not.
    private static func isControl(_ s: Unicode.Scalar) -> Bool {
        s != "\t" && (s.value <= 0x1F || s.value == 0x7F)
    }
}

// Values to be written
//
// The only way to make one from outside the package, which keeps `Payload` out of the API.

extension TOMLValue {
    /// Line 0, which nothing reads: a diagnostic only names a value that was parsed.
    private init(writing payload: Payload, quoting: Quoting = .basic) {
        self.init(payload: payload, quoting: quoting, line: 0)
    }

    public static func bool(_ flag: Bool) -> TOMLValue { TOMLValue(writing: .bool(flag)) }

    /// An integral one as a TOML integer: `8`, not `8.0`.
    public static func number(_ number: Double) -> TOMLValue {
        guard number == number.rounded(), let integer = Int64(exactly: number) else {
            return TOMLValue(writing: .float(number))
        }
        return TOMLValue(writing: .integer(integer))
    }

    public static func string(_ text: String) -> TOMLValue { TOMLValue(writing: .string(text)) }

    /// Text carrying a `'` is written `"…"` instead, since a literal string can't hold one.
    public static func literalString(_ text: String) -> TOMLValue {
        TOMLValue(writing: .string(text), quoting: .literal)
    }

    public static func array(_ elements: [TOMLValue]) -> TOMLValue {
        TOMLValue(writing: .array(elements))
    }
}

// The grammar: one method per production. The scanner counts its own lines, since a `"""` string or a
// multi-line array carries line breaks that belong to the value.

/// Indices are `String.Index`, so every range it hands back splices against the original string.
private struct TOMLScanner {
    private let scalars: String.UnicodeScalarView
    private(set) var index: String.Index
    private(set) var line = 1

    init(_ text: String) {
        scalars = text.unicodeScalars
        index = scalars.startIndex
        // A byte-order mark is not in any production. Editors write one; the spec has no opinion, and
        // refusing the first key of an otherwise valid file is the one reading nobody wants.
        if scalars.first == "\u{FEFF}" { index = scalars.index(after: index) }
    }

    var isAtEnd: Bool { index >= scalars.endIndex }
    var peek: Unicode.Scalar? { isAtEnd ? nil : scalars[index] }

    func peek(_ offset: Int) -> Unicode.Scalar? {
        guard let ahead = scalars.index(index, offsetBy: offset, limitedBy: scalars.endIndex),
              ahead < scalars.endIndex else { return nil }
        return scalars[ahead]
    }

    mutating func advance() {
        guard !isAtEnd else { return }
        index = scalars.index(after: index)
    }

    @discardableResult
    mutating func take(_ scalar: Unicode.Scalar) -> Bool {
        guard peek == scalar else { return false }
        advance()
        return true
    }

    /// All or nothing.
    @discardableResult
    mutating func take(_ scalar: Unicode.Scalar, count: Int) -> Bool {
        for offset in 0..<count where peek(offset) != scalar { return false }
        for _ in 0..<count { advance() }
        return true
    }

    // Whitespace, newlines, comments
    //
    // `ws = %x20 / %x09` and `newline = %x0A / %x0D.0A`, to the letter. Everything else the standard
    // library would call whitespace is ordinary content.

    mutating func skipSpaces() {
        while peek == " " || peek == "\t" { advance() }
    }

    var atNewline: Bool { peek == "\n" || (peek == "\r" && peek(1) == "\n") }

    /// A bare CR isn't a line ending: it's left for whatever it sits in to refuse as a control
    /// character.
    mutating func takeNewline() -> Bool {
        guard atNewline else { return false }
        if peek == "\r" { advance() }
        advance()
        line += 1
        return true
    }

    mutating func skipComment() throws {
        guard take("#") else { return }
        while let scalar = peek, !atNewline {
            guard !TOMLScanner.isControl(scalar) else {
                throw ConfigSyntaxError.syntax(
                    line: line, message: "a comment cannot contain \(TOMLScanner.name(of: scalar))")
            }
            advance()
        }
    }

    mutating func skipBlanks() throws {
        while true {
            skipSpaces()
            if peek == "#" { try skipComment() }
            if !takeNewline() { return }
        }
    }

    mutating func endOfStatement(from start: String.Index, line: Int,
                                 after what: String) throws -> Range<String.Index> {
        skipSpaces()
        var stop = index
        if peek == "#" {
            try skipComment()
            stop = index
        }
        guard isAtEnd || atNewline else {
            throw ConfigSyntaxError.syntax(line: line, message: "unexpected text after \(what)")
        }
        _ = takeNewline()
        return start..<stop
    }

    // Keys

    mutating func header() throws -> (path: [String], isElement: Bool) {
        let line = self.line
        advance()                                   // the opening '['
        let isElement = take("[")
        let closer = isElement ? "]]" : "]"
        let (path, _) = try keyPath()
        skipSpaces()
        guard take("]"), !isElement || take("]") else {
            throw ConfigSyntaxError.syntax(
                line: line, message: "unterminated table header — expected '\(closer)'")
        }
        return (path, isElement)
    }

    mutating func keyPath() throws -> (segments: [String], last: Range<String.Index>) {
        var segments: [String] = []
        var last = index..<index
        while true {
            skipSpaces()
            let start = index
            switch peek {
            case "\"":
                segments.append(try basicString())
            case "'":
                segments.append(try literalString())
            default:
                var bare = ""
                while let scalar = peek, TOMLScanner.isBareKey(scalar) {
                    bare.unicodeScalars.append(scalar)
                    advance()
                }
                // A scalar that is neither part of a key nor anything that may follow one names the
                // mistake — `café`, or a hyphen pasted from a web page — far better than the `=` that
                // will be missing further along the line.
                if let scalar = peek, !atNewline, !TOMLScanner.followsKey(scalar) {
                    while let scalar = peek, !atNewline, !TOMLScanner.followsKey(scalar) {
                        bare.unicodeScalars.append(scalar)
                        advance()
                    }
                    throw ConfigSyntaxError.syntax(line: line, message: "invalid key '\(bare)'")
                }
                guard !bare.isEmpty else {
                    throw ConfigSyntaxError.syntax(line: line, message: "empty key")
                }
                segments.append(bare)
            }
            last = start..<index
            skipSpaces()
            guard take(".") else { return (segments, last) }
        }
    }

    // Values

    mutating func value() throws -> (TOMLValue.Payload, TOMLValue.Quoting) {
        switch peek {
        case "\"":
            if peek(1) == "\"" && peek(2) == "\"" { return (.string(try multilineBasicString()), .basic) }
            return (.string(try basicString()), .basic)
        case "'":
            if peek(1) == "'" && peek(2) == "'" {
                return (.string(try multilineLiteralString()), .literal)
            }
            return (.string(try literalString()), .literal)
        case "[":
            return (try array(), .basic)
        case "{":
            return (try inlineTable(), .basic)
        default:
            return (try bareValue(), .basic)
        }
    }

    private mutating func bareValue() throws -> TOMLValue.Payload {
        let line = self.line
        var word = ""
        while let scalar = peek, !TOMLScanner.endsValue(scalar), !atNewline {
            word.unicodeScalars.append(scalar)
            advance()
        }
        // A local date-time may be spelled with a space where the `T` goes, and a space is otherwise
        // the end of a value — so a date takes the rest with it, and only a date may.
        if peek == " ", TOMLScanner.isDate(word), let next = peek(1), ("0"..."9").contains(next) {
            advance()
            word += " "
            while let scalar = peek, !TOMLScanner.endsValue(scalar), !atNewline {
                word.unicodeScalars.append(scalar)
                advance()
            }
        }
        if word == "true" { return .bool(true) }
        if word == "false" { return .bool(false) }
        if let dateTime = try TOMLScanner.dateTime(word, line: line) { return dateTime }
        return try TOMLScanner.number(word, line: line)
    }

    /// Unlike an array, it opens and closes on one line, and a trailing comma is a mistake.
    private mutating func inlineTable() throws -> TOMLValue.Payload {
        let opened = line
        advance()                                   // the opening '{'
        var contents = TOMLTable(origin: .inline, line: opened)
        skipSpaces()
        if take("}") { return .table(contents) }

        while true {
            skipSpaces()
            guard !isAtEnd, !atNewline else {
                throw ConfigSyntaxError.syntax(
                    line: opened, message: "unterminated inline table — it must open and close on one line")
            }
            let line = self.line
            let start = index
            let (names, keySpan) = try keyPath()
            skipSpaces()
            guard take("=") else {
                throw ConfigSyntaxError.syntax(line: line, message: "expected 'key = value'")
            }
            skipSpaces()
            let valueStart = index
            let (payload, quoting) = try value()
            let span = TOMLSpan(value: valueStart..<index, key: keySpan, statement: start..<index)
            let value = TOMLValue(payload: payload, quoting: quoting, line: line, span: span)
            try contents.set(names, under: [], to: value, line: line,
                             reporting: names.joined(separator: "."))
            skipSpaces()
            if take(",") { continue }
            guard take("}") else {
                throw ConfigSyntaxError.syntax(
                    line: line, message: "expected ',' or '}' in an inline table")
            }
            return .table(contents)
        }
    }

    private mutating func array() throws -> TOMLValue.Payload {
        let opened = line
        advance()                                   // the opening '['
        var elements: [TOMLValue] = []
        while true {
            try skipBlanks()
            guard !isAtEnd else {
                throw ConfigSyntaxError.syntax(line: opened, message: "unterminated array")
            }
            if take("]") { return .array(elements) }

            let line = self.line
            let start = index
            let (payload, quoting) = try value()
            let span = TOMLSpan(value: start..<index, key: start..<start, statement: start..<index)
            elements.append(TOMLValue(payload: payload, quoting: quoting, line: line, span: span))

            try skipBlanks()
            if take(",") { continue }
            guard peek == "]" else {
                throw ConfigSyntaxError.syntax(line: line, message: "expected ',' or ']' in array")
            }
        }
    }

    // Strings

    private mutating func basicString() throws -> String {
        let opened = line
        advance()                                   // the opening quote
        var result = ""
        while let scalar = peek {
            if atNewline { break }
            if scalar == "\"" { advance(); return result }
            if scalar == "\\" {
                advance()
                result.unicodeScalars.append(contentsOf: try escape())
                continue
            }
            guard !TOMLScanner.isControl(scalar) else {
                throw ConfigSyntaxError.syntax(
                    line: line, message: "a string cannot contain \(TOMLScanner.name(of: scalar))")
            }
            result.unicodeScalars.append(scalar)
            advance()
        }
        throw ConfigSyntaxError.syntax(line: opened, message: "unterminated string")
    }

    private mutating func literalString() throws -> String {
        let opened = line
        advance()                                   // the opening quote
        var result = ""
        while let scalar = peek {
            if atNewline { break }
            if scalar == "'" { advance(); return result }
            guard !TOMLScanner.isControl(scalar) else {
                throw ConfigSyntaxError.syntax(
                    line: line, message: "a string cannot contain \(TOMLScanner.name(of: scalar))")
            }
            result.unicodeScalars.append(scalar)
            advance()
        }
        throw ConfigSyntaxError.syntax(line: opened, message: "unterminated string")
    }

    private mutating func multilineBasicString() throws -> String {
        let opened = line
        take("\"", count: 3)
        _ = takeNewline()
        var result = ""
        while peek != nil {
            if peek == "\"" {
                let run = quoteRun("\"")
                result += run.text
                if run.closed { return result }
                continue
            }
            if takeNewline() { result += "\n"; continue }
            let scalar = scalars[index]
            if scalar == "\\" {
                if try skipLineEndingBackslash() { continue }
                advance()
                result.unicodeScalars.append(contentsOf: try escape())
                continue
            }
            guard !TOMLScanner.isControl(scalar) else {
                throw ConfigSyntaxError.syntax(
                    line: line, message: "a string cannot contain \(TOMLScanner.name(of: scalar))")
            }
            result.unicodeScalars.append(scalar)
            advance()
        }
        throw ConfigSyntaxError.syntax(line: opened, message: "unterminated string")
    }

    private mutating func multilineLiteralString() throws -> String {
        let opened = line
        take("'", count: 3)
        _ = takeNewline()
        var result = ""
        while peek != nil {
            if peek == "'" {
                let run = quoteRun("'")
                result += run.text
                if run.closed { return result }
                continue
            }
            if takeNewline() { result += "\n"; continue }
            let scalar = scalars[index]
            guard !TOMLScanner.isControl(scalar) else {
                throw ConfigSyntaxError.syntax(
                    line: line, message: "a string cannot contain \(TOMLScanner.name(of: scalar))")
            }
            result.unicodeScalars.append(scalar)
            advance()
        }
        throw ConfigSyntaxError.syntax(line: opened, message: "unterminated string")
    }

    /// Up to two quotes before a closing three belong to the body (`""""` is a quote and a delimiter),
    /// so the run is measured rather than matched.
    private mutating func quoteRun(_ quote: Unicode.Scalar) -> (closed: Bool, text: String) {
        var run = 0
        while peek(run) == quote { run += 1 }
        let body = run < 3 ? run : min(run - 3, 2)
        for _ in 0..<(run < 3 ? run : body + 3) { advance() }
        return (run >= 3, String(repeating: String(quote), count: body))
    }

    /// A `\` that ends a line: it and every space, tab and line ending after it are dropped. `false`
    /// when the backslash begins an ordinary escape instead.
    private mutating func skipLineEndingBackslash() throws -> Bool {
        var lookahead = 1
        while peek(lookahead) == " " || peek(lookahead) == "\t" { lookahead += 1 }
        guard peek(lookahead) == "\n" || (peek(lookahead) == "\r" && peek(lookahead + 1) == "\n")
        else { return false }
        advance()
        while true {
            skipSpaces()
            if takeNewline() { continue }
            return true
        }
    }

    /// What follows a `\` in a basic string. The cursor is past the backslash.
    private mutating func escape() throws -> [Unicode.Scalar] {
        guard let scalar = peek else {
            throw ConfigSyntaxError.syntax(line: line, message: "unterminated string")
        }
        advance()
        switch scalar {
        case "\"": return ["\""]
        case "\\": return ["\\"]
        case "b":  return ["\u{08}"]
        case "t":  return ["\t"]
        case "n":  return ["\n"]
        case "f":  return ["\u{0C}"]
        case "r":  return ["\r"]
        case "u":  return [try unicodeEscape(digits: 4)]
        case "U":  return [try unicodeEscape(digits: 8)]
        default:
            throw ConfigSyntaxError.syntax(line: line, message: "unknown escape '\\\(scalar)'")
        }
    }

    /// A surrogate half is in range but no scalar, which `Unicode.Scalar(_:)` refuses.
    private mutating func unicodeEscape(digits: Int) throws -> Unicode.Scalar {
        var hex = ""
        for _ in 0..<digits {
            guard let scalar = peek, TOMLScanner.isHexDigit(scalar) else {
                throw ConfigSyntaxError.syntax(
                    line: line, message: "an escape needs \(digits) hexadecimal digits")
            }
            hex.unicodeScalars.append(scalar)
            advance()
        }
        guard let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value) else {
            throw ConfigSyntaxError.syntax(
                line: line, message: "'\\u\(hex)' is not a Unicode character")
        }
        return scalar
    }

    // Character classes
    //
    // Spelled as scalar ranges because that is how the ABNF spells them, and because every Swift
    // property that looks like the right question — `isLetter`, `isNumber`, `isWhitespace` — answers a
    // Unicode-wide one instead.

    static func isBareKey(_ s: Unicode.Scalar) -> Bool {
        ("A"..."Z").contains(s) || ("a"..."z").contains(s) || ("0"..."9").contains(s)
            || s == "-" || s == "_"
    }

    private static func isHexDigit(_ s: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(s) || ("a"..."f").contains(s) || ("A"..."F").contains(s)
    }

    /// A line ending is among them: a multi-line string admits one as a break, never as content.
    private static func isControl(_ s: Unicode.Scalar) -> Bool {
        s.value <= 0x08 || (0x0A...0x1F).contains(s.value) || s.value == 0x7F
    }

    private static func endsValue(_ s: Unicode.Scalar) -> Bool {
        s == " " || s == "\t" || s == "," || s == "]" || s == "}" || s == "#" || s == "\r"
    }

    private static func followsKey(_ s: Unicode.Scalar) -> Bool {
        s == " " || s == "\t" || s == "." || s == "=" || s == "]" || s == "#"
    }

    private static func name(of s: Unicode.Scalar) -> String {
        String(format: "the control character U+%04X", s.value)
    }

    // Numbers
    //
    // Validated before `Double(_:)` sees the text: the standard library reads `0x1p3`, `007`, `.5` and
    // `5.`, and TOML admits none of them.

    static func number(_ text: String, line: Int) throws -> TOMLValue.Payload {
        func refuse() -> ConfigSyntaxError {
            .syntax(line: line, message: "cannot read '\(text)' as a value")
        }
        var rest = Substring(text)
        var negative = false
        var signed = false
        if rest.first == "+" || rest.first == "-" {
            negative = rest.first == "-"
            signed = true
            rest = rest.dropFirst()
        }
        if rest == "inf" { return .float(negative ? -.infinity : .infinity) }
        if rest == "nan" { return .float(.nan) }

        // A radix integer takes no sign at all — not even a `+` — and no fraction, so it is the whole
        // value or a mistake.
        for (prefix, radix) in [("0x", 16), ("0o", 8), ("0b", 2)] where rest.hasPrefix(prefix) {
            var body = rest.dropFirst(2)
            guard !signed, let digits = TOMLScanner.digits(&body, radix: radix), body.isEmpty,
                  let value = Int64(digits, radix: radix)
            else { throw refuse() }
            return .integer(value)
        }

        guard let whole = TOMLScanner.digits(&rest) else { throw refuse() }
        // `0` alone is the only integer part that may begin with one.
        guard whole == "0" || !whole.hasPrefix("0") else { throw refuse() }
        var literal = (negative ? "-" : "") + whole
        var isFloat = false

        if rest.first == "." {
            rest = rest.dropFirst()
            guard let fraction = TOMLScanner.digits(&rest) else { throw refuse() }
            literal += "." + fraction
            isFloat = true
        }
        if rest.first == "e" || rest.first == "E" {
            rest = rest.dropFirst()
            var exponent = ""
            if rest.first == "+" || rest.first == "-" {
                exponent = rest.first == "-" ? "-" : ""
                rest = rest.dropFirst()
            }
            // The exponent is the one integer TOML lets begin with a zero.
            guard let value = TOMLScanner.digits(&rest) else { throw refuse() }
            literal += "e" + exponent + value
            isFloat = true
        }
        guard rest.isEmpty else { throw refuse() }

        if isFloat {
            guard let value = Double(literal), value.isFinite else { throw refuse() }
            return .float(value)
        }
        // An integer outside `Int64` is a number TOML defines and no type here holds. Saying so beats
        // rounding it into a `Double` and reading it back as something the file does not say.
        guard let value = Int64(literal) else {
            throw ConfigSyntaxError.syntax(
                line: line, message: "'\(text)' is too large for a 64-bit integer")
        }
        return .integer(value)
    }

    // Dates and times

    /// Shape only, not the calendar: shape is what makes `1979-02-30` a bad date rather than an
    /// unreadable number.
    static func isDate(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars.prefix(10))
        guard scalars.count == 10 else { return false }
        return scalars.enumerated().allSatisfy { index, scalar in
            index == 4 || index == 7 ? scalar == "-" : ("0"..."9").contains(scalar)
        }
    }

    /// `nil` when it isn't shaped like one, for the number reader to try.
    static func dateTime(_ text: String, line: Int) throws -> TOMLValue.Payload? {
        func refuse() -> ConfigSyntaxError {
            .syntax(line: line, message: "'\(text)' is not a valid date or time")
        }
        // A local time is the one form with no date in front of it.
        if text.count >= 8, Array(text)[2] == ":" {
            guard time(text) else { throw refuse() }
            return .dateTime(text)
        }
        guard isDate(text) else { return nil }
        guard date(String(text.prefix(10))) else { throw refuse() }
        var rest = Substring(text.dropFirst(10))
        if rest.isEmpty { return .dateTime(text) }               // local date

        guard rest.first == "T" || rest.first == "t" || rest.first == " " else { throw refuse() }
        rest = rest.dropFirst()
        // An offset closes the value: `Z`, or `±HH:MM` after the seconds.
        var offset = Substring()
        if let last = rest.last, last == "Z" || last == "z" {
            rest = rest.dropLast()
        } else if let sign = rest.dropFirst(8).firstIndex(where: { $0 == "+" || $0 == "-" }) {
            offset = rest[sign...]
            rest = rest[..<sign]
        }
        guard time(String(rest)), offset.isEmpty || zone(String(offset)) else { throw refuse() }
        return .dateTime(text)
    }

    private static func date(_ text: String) -> Bool {
        let parts = text.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]),
              let day = Int(parts[2]), (1...12).contains(month)
        else { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...lengths[month - 1]).contains(day)
    }

    /// `HH:MM:SS` with an optional fractional second. Leap seconds are why 60 is a legal value.
    private static func time(_ text: String) -> Bool {
        let body = text.split(separator: ".", omittingEmptySubsequences: false)
        guard body.count <= 2 else { return false }
        if body.count == 2, body[1].isEmpty || !body[1].allSatisfy({ $0.isASCII && $0.isNumber }) {
            return false
        }
        let parts = body[0].split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ $0.count == 2 }),
              body[0].allSatisfy({ $0 == ":" || $0.isASCII && $0.isNumber }),
              let hour = Int(parts[0]), let minute = Int(parts[1]), let second = Int(parts[2])
        else { return false }
        return (0...23).contains(hour) && (0...59).contains(minute) && (0...60).contains(second)
    }

    private static func zone(_ text: String) -> Bool {
        guard text.count == 6, text.first == "+" || text.first == "-" else { return false }
        let parts = text.dropFirst().split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.count == 2 }),
              let hour = Int(parts[0]), let minute = Int(parts[1])
        else { return false }
        return (0...23).contains(hour) && (0...59).contains(minute)
    }

    /// `_` may separate digits, but never lead, trail or double.
    private static func digits(_ rest: inout Substring, radix: Int = 10) -> String? {
        var out = ""
        var afterDigit = false
        while let character = rest.first {
            if let value = character.hexDigitValue, value < radix {
                out.append(character)
                afterDigit = true
            } else if character == "_", afterDigit {
                afterDigit = false
            } else {
                break
            }
            rest = rest.dropFirst()
        }
        return afterDigit ? out : nil
    }
}
