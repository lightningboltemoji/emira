import EmiraCore

/// Every field is a `let`: an edit replaces the whole document, so the text, the spans and the `Config`
/// can't disagree.
public struct ConfigDocument {

    private let text: String
    /// Kept whole: the schema consumes a copy, so the spans survive the read.
    private let table: TOMLTable
    /// Per file: Swift reads `"\r\n"` as one grapheme, so a CRLF file's lines end in CRLF, and a line
    /// this adds has to match.
    private let terminator: String

    public let config: Config

    public init(_ text: String) throws {
        let table = try TOMLTable.parse(text)
        var consumable = table
        self.config = try Config(reading: &consumable)
        self.table = table
        self.text = text
        self.terminator = text.first(where: \.isNewline).map(String.init) ?? "\n"
    }

    public var rendered: String { text }

    /// `key` is dotted as the parse flattens it: `"layout.column-gap"`. Not for an element of a
    /// `[[window-rules]]`, whose positional index is `TOMLTable.takeArray`'s own detail: rules need an
    /// API that moves whole blocks.
    public mutating func set(_ key: String, to value: TOMLValue) throws {
        var edited = text
        if let span = table.span(of: key) {
            edited.replaceSubrange(span.value, with: value.spelled)
        } else {
            try insert(key, value, into: &edited)
        }
        try commit(edited)
    }

    /// A default is removed rather than written. Decided here rather than at a call site, so
    /// `emira config set` and the settings window can't disagree about it.
    public mutating func set(_ setting: Setting, to value: TOMLValue) throws {
        if setting.isDefault(value) {
            try remove(setting.key)
        } else {
            try set(setting.key, to: value)
        }
    }

    /// `set(_:to:)`'s rule for a key whose default isn't a constant (a per-side outer gap defaults to
    /// `outer-gap`): set it, then take the line back out if the file reads the same without it.
    public mutating func setOrUnset(_ key: String, to value: TOMLValue) throws {
        var written = self
        try written.set(key, to: value)

        var pruned = written
        do {
            try pruned.remove(key)
            self = pruned.config == written.config ? pruned : written
        } catch {
            self = written
        }
    }

    /// One splice rather than a `remove` and a `set`, which could fail halfway with the binding deleted,
    /// and would move the line to the end of its table. Both keys must be in the same table.
    public mutating func rename(_ key: String, to newKey: String) throws {
        guard key != newKey else { return }
        guard let span = table.span(of: key) else { return }

        let (table: oldTable, name: _) = Self.split(key)
        let (table: newTable, name: newName) = Self.split(newKey)
        guard oldTable == newTable else {
            throw ConfigSyntaxError.badValue(
                line: table.line(of: key) ?? 0, key: key,
                message: "cannot be renamed into another table — '\(newKey)' is not written here")
        }

        var edited = text
        edited.replaceSubrange(span.key, with: TOMLTable.spell(key: newName))
        try commit(edited)
    }

    /// Spelled the way the file spells them, in file order.
    public func names(under table: String) -> [String] {
        self.table.names(under: table)
    }

    private static func split(_ key: String) -> (table: String, name: String) {
        var path = key.split(separator: ".").map(String.init)
        let name = path.popLast() ?? key
        return (path.joined(separator: "."), name)
    }

    /// The whole statement, its trailing comment and every line of a multi-line value included.
    public mutating func remove(_ key: String) throws {
        guard let span = table.span(of: key) else { return }
        try refuseInline(key)
        var edited = text
        edited.removeSubrange(withTerminator(span.statement))
        try commit(edited)
    }

    /// Reads the edited text from scratch rather than shifting spans, which can't fall out of step and
    /// costs one parse of a page-long file. A refused edit throws before the assignment.
    private mutating func commit(_ edited: String) throws {
        self = try ConfigDocument(edited)
    }

    /// Under the deepest table on the key's path that has a header. A table between that one and the key
    /// made by a dotted key can't be given a header of its own, which TOML would read as defining it
    /// twice, so the key is written dotted from there; otherwise the key's table gets a header.
    private func insert(_ key: String, _ value: TOMLValue, into edited: inout String) throws {
        try refuseInline(key)
        var path = key.split(separator: ".").map(String.init)
        let name = path.popLast() ?? key
        let along = table.tables(along: path)
        let headed = along.lastIndex { $0.extent != nil }
        let below = headed.map { $0 + 1 } ?? 0

        if below == path.count || along[below...].contains(where: { $0.origin == .dotted }) {
            let statement = Self.statement(path[below...] + [name], value)
            if let headed, let extent = along[headed].extent {
                // The run ends at the last key line, not at the blank line or comment that may follow
                // it, so the new key joins the table rather than the gap after it.
                edited.insert(contentsOf: terminator + statement, at: extent.upperBound)
            } else if let end = table.topLevelEnd {
                edited.insert(contentsOf: terminator + statement, at: end)
            } else if let first = table.firstHeaderStart {
                // TOML puts a top-level key before every header.
                edited.insert(contentsOf: statement + terminator + terminator, at: first)
            } else {
                append(statement, to: &edited)
            }
        } else {
            let header = "[" + path.map(TOMLTable.spell(key:)).joined(separator: ".") + "]"
            let block = header + terminator + Self.statement([name], value)
            // Beside its parent, so a file grouped by table stays grouped.
            if let headed, let end = along[headed].blockEnd {
                edited.insert(contentsOf: terminator + terminator + block, at: end)
            } else {
                append(block, to: &edited)
            }
        }
    }

    private static func statement<Names: Sequence>(_ names: Names, _ value: TOMLValue) -> String
    where Names.Element == String {
        names.map(TOMLTable.spell(key:)).joined(separator: ".") + " = " + value.spelled
    }

    /// An inline table opens and closes on one line, so a key can't be added or removed without
    /// rewriting it, and the writer only splices.
    private func refuseInline(_ key: String) throws {
        let path = key.split(separator: ".").dropLast().map(String.init)
        guard let inline = table.tables(along: path).first(where: { $0.origin == .inline }) else { return }
        throw ConfigSyntaxError.badValue(
            line: inline.line, key: key,
            message: "is in an inline table, which can't be edited here — write that table under a "
                   + "[header] of its own first")
    }

    /// A file that didn't end in a terminator gains one: the one byte an append moves unasked.
    private func append(_ block: String, to edited: inout String) {
        if let last = edited.last, !last.isNewline { edited += terminator }
        if !edited.isEmpty { edited += terminator }
        edited += block + terminator
    }

    /// A statement's range grown to swallow the terminator that ends it — or, on a last line that has
    /// none, the terminator before it, so removing it doesn't leave a blank line in its place.
    private func withTerminator(_ statement: Range<String.Index>) -> Range<String.Index> {
        if statement.upperBound < text.endIndex, text[statement.upperBound].isNewline {
            return statement.lowerBound..<text.index(after: statement.upperBound)
        }
        if statement.lowerBound > text.startIndex {
            return text.index(before: statement.lowerBound)..<statement.upperBound
        }
        return statement
    }
}
