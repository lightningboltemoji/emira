import Foundation
import EmiraCore

public enum ConfigSyntaxError: Error, Equatable, CustomStringConvertible {
    case syntax(line: Int, message: String)
    case duplicateKey(line: Int, key: String)
    case unknownKey(line: Int, key: String)
    case badValue(line: Int, key: String, message: String)

    public var description: String { "line \(line): \(message)" }

    /// Without the line, for a value that never came from one: `emira config set` reads through these
    /// same codecs.
    public var message: String {
        switch self {
        case .syntax(_, let message):
            return message
        case .duplicateKey(_, let key):
            return "'\(key)' is set twice"
        case .unknownKey(_, let key):
            return "unknown setting '\(key)'"
        case .badValue(_, let key, let message):
            return "'\(key)' \(message)"
        }
    }

    public var line: Int {
        switch self {
        case .syntax(let line, _), .duplicateKey(let line, _),
             .unknownKey(let line, _), .badValue(let line, _, _):
            return line
        }
    }

    /// An array-of-tables element is read as a table of its own, so its keys arrive bare (`app-id`) and
    /// a diagnostic has to name the table they were written under.
    func qualified(by prefix: String) -> ConfigSyntaxError {
        switch self {
        case .syntax:
            return self
        case .duplicateKey(let line, let key):
            return .duplicateKey(line: line, key: "\(prefix).\(key)")
        case .unknownKey(let line, let key):
            return .unknownKey(line: line, key: "\(prefix).\(key)")
        case .badValue(let line, let key, let message):
            return .badValue(line: line, key: "\(prefix).\(key)", message: message)
        }
    }
}

extension Config {

    public static func parse(_ text: String) throws -> Config {
        var table = try TOMLTable.parse(text)
        return try Config(reading: &table)
    }

    /// Split from `parse` so `ConfigDocument` can parse once and keep an uneaten copy for its spans.
    init(reading table: inout TOMLTable) throws {
        var config = Config()

        // Accepted even with no key written under them, so an empty `[layuot]` is still left over.
        for name in ConfigSchema.tables { table.acceptTable(name) }

        for setting in ConfigSchema.settings {
            guard let value = table.take(setting.key) else { continue }
            try setting.apply(value, &config)
        }

        config.outerGaps = try table.edgeInsets("layout.outer-gap").applied(to: config.outerGaps)

        table.acceptTable("keys")
        if let bindings = try table.keyBindings("keys") { config.keys = bindings }

        if let rules = try table.windowRules("window-rules") { config.windowRules = rules }

        if let rules = try table.displayRules("display") { config.displays = rules }

        if let rules = try table.drawerRules("drawer") { config.drawerRules = rules }

        if let leftover = table.leftovers.first {
            throw ConfigSyntaxError.unknownKey(line: leftover.line, key: leftover.key)
        }
        self = config
    }
}

// Each reader is a `static` over a value already taken, so a schema codec and a bespoke section say the
// same sentence; the `mutating` wrappers take the key first.

extension TOMLTable {

    static func bool(_ value: TOMLValue, key: String) throws -> Bool {
        guard case .bool(let flag) = value.payload else {
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "must be true or false, not \(value.kindName)")
        }
        return flag
    }

    fileprivate mutating func bool(_ key: String) throws -> Bool? {
        try take(key).map { try Self.bool($0, key: key) }
    }

    static func word<T: RawRepresentable & CaseIterable>(
        _ value: TOMLValue, key: String
    ) throws -> T where T.RawValue == String {
        guard case .string(let text) = value.payload else {
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "must be a word in quotes, not \(value.kindName)")
        }
        guard let word = T(rawValue: text) else {
            let legal = T.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: " or ")
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "must be \(legal), not \"\(text)\"")
        }
        return word
    }

    /// Two bounds rather than a range, because the two failures read differently ("must be at least 0"
    /// against "must be greater than 0").
    fileprivate mutating func number(
        _ key: String, atLeast minimum: Double? = nil, greaterThan exclusive: Double? = nil
    ) throws -> Double? {
        guard let value = take(key) else { return nil }
        return try Self.number(value, key: key, atLeast: minimum, greaterThan: exclusive)
    }

    static func number(
        _ value: TOMLValue, key: String, atLeast minimum: Double? = nil,
        greaterThan exclusive: Double? = nil
    ) throws -> Double {
        // Either numeric kind: no setting tells `8` from `8.0`.
        guard let number = value.asDouble else {
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "must be a number, not \(value.kindName)")
        }
        // `inf` and `nan` would pass every bound below.
        guard number.isFinite else {
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "must be a finite number")
        }
        if let minimum, number < minimum {
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "must be at least \(TOMLValue.spell(minimum))")
        }
        if let exclusive, number <= exclusive {
            throw ConfigSyntaxError.badValue(
                line: value.line, key: key,
                message: "must be greater than \(TOMLValue.spell(exclusive))")
        }
        return number
    }

    /// A base key and per-side keys, spelled flat: `outer-gap.left` would make one key both a scalar and
    /// a table, which TOML forbids.
    fileprivate mutating func edgeInsets(_ key: String) throws -> EdgeInsetsPatch {
        var patch = EdgeInsetsPatch()
        if let uniform = try number(key, atLeast: 0) {
            patch = EdgeInsetsPatch(top: uniform, left: uniform, bottom: uniform, right: uniform)
        }
        // Read order, not file order, decides which of two bad sides is reported.
        let sides: [(String, WritableKeyPath<EdgeInsetsPatch, Double?>)] = [
            ("top", \.top), ("left", \.left), ("bottom", \.bottom), ("right", \.right),
        ]
        for (name, edge) in sides {
            guard let value = try number("\(key)-\(name)", atLeast: 0) else { continue }
            patch[keyPath: edge] = value
        }
        return patch
    }

    fileprivate mutating func presetSize(_ key: String) throws -> PresetSize? {
        guard let value = take(key) else { return nil }
        return Self.presetSize(try Self.number(value, key: key, greaterThan: 0))
    }

    /// So `1.0` is a full-width column, not a one-point one.
    static func presetSize(_ number: Double) -> PresetSize {
        number <= 1 ? .proportion(number) : .fixed(number)
    }

    static func presetCycle(_ value: TOMLValue, key: String) throws -> PresetCycle {
        guard case .array(let elements) = value.payload else {
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "must be an array, not \(value.kindName)")
        }
        guard !elements.isEmpty else {
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "must list at least one width")
        }
        let sizes = try elements.map { element -> PresetSize in
            Self.presetSize(try Self.number(element, key: key, greaterThan: 0))
        }
        return PresetCycle(sizes)
    }

    /// Duplicates are caught on the chord: `cmd-alt-h` and `alt-cmd-h` are two TOML keys and one hotkey.
    fileprivate mutating func keyBindings(_ prefix: String) throws -> [KeyBinding]? {
        let entries = takeAll(under: prefix)
        guard !entries.isEmpty else { return nil }

        var bindings: [KeyBinding] = []
        var seen: Set<KeyChord> = []
        for entry in entries {
            let line = entry.value.line
            let chord: KeyChord
            do {
                chord = try KeyChord.parse(entry.key)
            } catch let error as KeyChordSyntaxError {
                throw ConfigSyntaxError.badValue(
                    line: line, key: "\(prefix).\(entry.key)",
                    message: "is not a key combination — \(error)")
            }
            guard case .string(let text) = entry.value.payload else {
                throw ConfigSyntaxError.badValue(
                    line: line, key: "\(prefix).\(chord)",
                    message: "must be a command in quotes, not \(entry.value.kindName)")
            }
            let command: Command
            do {
                command = try Command.parse(line: text)
            } catch let error as CommandSyntaxError {
                throw ConfigSyntaxError.badValue(
                    line: line, key: "\(prefix).\(chord)", message: "must be a command — \(error)")
            }
            // The one command whose argument this file can check and the core cannot: it names a setting.
            if case .override(let intent) = command {
                do {
                    try ConfigOverrides.check(intent)
                } catch let error as ConfigSyntaxError {
                    throw ConfigSyntaxError.badValue(
                        line: line, key: "\(prefix).\(chord)",
                        message: "must be a command — 'config override': \(error.message)")
                }
            }
            guard seen.insert(chord).inserted else {
                throw ConfigSyntaxError.duplicateKey(line: line, key: "\(prefix).\(chord)")
            }
            bindings.append(KeyBinding(chord, command))
        }
        return bindings
    }

    fileprivate mutating func windowRules(_ prefix: String) throws -> [WindowRule]? {
        guard let elements = takeArray(of: prefix) else {
            try refuseSingleTable(prefix, listing: "rules")
            return nil
        }

        return try elements.map { element in
            var body = element.table
            var rule = WindowRule()
            do {
                rule.appId = try body.string("app-id")
                rule.appIdRegex = try body.pattern("app-id-regex")
                rule.title = try body.string("title")
                rule.titleRegex = try body.pattern("title-regex")
                rule.role = try body.windowRole("role")
                rule.smallerThanFocused = try body.number("smaller-than-focused", greaterThan: 0)
                rule.fromFocusedApp = try body.bool("from-focused-app")
                rule.workspace = try body.workspaceName("workspace")
                rule.float = try body.bool("float")
                rule.width = try body.presetSize("width")
                rule.drawer = try body.drawerName("drawer")
                if let leftover = body.leftovers.first {
                    throw ConfigSyntaxError.unknownKey(line: leftover.line, key: leftover.key)
                }
            } catch let error as ConfigSyntaxError {
                throw error.qualified(by: prefix)
            }
            guard rule.hasMatcher else {
                throw ConfigSyntaxError.badValue(
                    line: element.line, key: prefix,
                    message: "must match something — set app-id, app-id-regex, title, title-regex, "
                           + "role, smaller-than-focused or from-focused-app")
            }
            guard rule.hasAction else {
                throw ConfigSyntaxError.badValue(
                    line: element.line, key: prefix,
                    message: "must do something — set workspace, float, width or drawer")
            }
            guard !rule.contradictsItself else {
                throw ConfigSyntaxError.badValue(
                    line: element.line, key: prefix,
                    message: "floats a window and then places it on the strip — a floating window has "
                           + "no column, so drop 'float = true' or drop the workspace and width")
            }
            guard !rule.drawerContradictsItself else {
                throw ConfigSyntaxError.badValue(
                    line: element.line, key: prefix,
                    message: "puts a window in a drawer and then places it on the strip — a drawer's "
                           + "window is on no workspace and takes its drawer's size, so drop the "
                           + "workspace and width")
            }
            return rule
        }
    }

    fileprivate mutating func displayRules(_ prefix: String) throws -> [DisplayRule]? {
        guard let elements = takeArray(of: prefix) else {
            try refuseSingleTable(prefix, listing: "displays")
            return nil
        }

        return try elements.map { element in
            var body = element.table
            var rule = DisplayRule()
            do {
                rule.name = try body.string("name")
                rule.nameRegex = try body.pattern("name-regex")
                rule.columnGap = try body.layout("column-gap", \.columnGap)
                rule.windowGap = try body.layout("window-gap", \.windowGap)
                rule.outerGaps = try body.edgeInsets("outer-gap")
                if let leftover = body.leftovers.first {
                    // A `[layout]` key no display overrides is a different mistake from a typo.
                    guard ConfigSchema.setting(for: "layout.\(leftover.key)") != nil else {
                        throw ConfigSyntaxError.unknownKey(line: leftover.line, key: leftover.key)
                    }
                    throw ConfigSyntaxError.badValue(
                        line: leftover.line, key: leftover.key,
                        message: "is set in [layout] for every display — a display can only set "
                               + "column-gap, window-gap and outer-gap")
                }
            } catch let error as ConfigSyntaxError {
                throw error.qualified(by: prefix)
            }
            guard rule.hasMatcher else {
                throw ConfigSyntaxError.badValue(
                    line: element.line, key: prefix,
                    message: "must name a display — set name or name-regex")
            }
            guard rule.hasOverride else {
                throw ConfigSyntaxError.badValue(
                    line: element.line, key: prefix,
                    message: "must set something — column-gap, window-gap or outer-gap")
            }
            return rule
        }
    }

    /// Each block a partial `[drawers]`, spelled as `[drawers]` spells it, for one drawer by name.
    fileprivate mutating func drawerRules(_ prefix: String) throws -> [DrawerRule]? {
        guard let elements = takeArray(of: prefix) else {
            try refuseSingleTable(prefix, listing: "drawers")
            return nil
        }

        return try elements.map { element in
            var body = element.table
            let name: String
            var rule: DrawerRule
            do {
                guard let named = try body.drawerName("name") else {
                    throw ConfigSyntaxError.badValue(line: element.line, key: prefix,
                                                     message: "must name a drawer — set name")
                }
                name = named
                rule = DrawerRule(name: name)
                rule.top = try body.drawers("padding-top", \.drawers.padding.top)
                rule.left = try body.drawers("padding-left", \.drawers.padding.left)
                rule.bottom = try body.drawers("padding-bottom", \.drawers.padding.bottom)
                rule.right = try body.drawers("padding-right", \.drawers.padding.right)
                rule.backdropOpacity = try body.drawers("backdrop-opacity", \.drawers.backdropOpacity)
                if let leftover = body.leftovers.first {
                    throw ConfigSyntaxError.unknownKey(line: leftover.line, key: leftover.key)
                }
            } catch let error as ConfigSyntaxError {
                throw error.qualified(by: prefix)
            }
            guard rule.hasOverride else {
                throw ConfigSyntaxError.badValue(
                    line: element.line, key: prefix,
                    message: "must set something — padding-top, padding-left, padding-bottom, "
                           + "padding-right or backdrop-opacity")
            }
            return rule
        }
    }

    /// Read by `[drawers]`' own schema entry, as `layout(_:_:)` reads a display's gaps.
    fileprivate mutating func drawers<Value>(_ name: String, _ field: KeyPath<Config, Value>) throws -> Value? {
        guard let setting = ConfigSchema.setting(for: "drawers.\(name)"), let value = take(name) else {
            return nil
        }
        var scratch = Config()
        try setting.apply(value, spelled: name, &scratch)
        return scratch[keyPath: field]
    }

    /// One word, as a command names a drawer: a name the CLI couldn't spell would be a drawer nothing
    /// could open.
    fileprivate mutating func drawerName(_ key: String) throws -> String? {
        guard let value = take(key) else { return nil }
        guard case .string(let text) = value.payload, !text.isEmpty,
              !text.contains(where: \.isWhitespace) else {
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "must be a drawer's name in quotes, one word")
        }
        return text
    }

    /// `[prefix]` where the file wants `[[prefix]]` parses and then goes nowhere: say so, rather than
    /// let an unknown key imply a misspelling.
    private func refuseSingleTable(_ prefix: String, listing noun: String) throws {
        guard let stray = leftovers.first(where: { $0.key == prefix || $0.key.hasPrefix(prefix + ".") })
        else { return }
        throw ConfigSyntaxError.badValue(
            line: stray.line, key: prefix,
            message: "is a list of \(noun) — write each one under its own '[[\(prefix)]]'")
    }

    /// Read by `[layout]`'s own schema entry, so it's refused with the same bound and sentence.
    fileprivate mutating func layout<Value>(_ name: String, _ field: KeyPath<Config, Value>) throws -> Value? {
        guard let setting = ConfigSchema.setting(for: "layout.\(name)"), let value = take(name) else {
            return nil
        }
        var scratch = Config()
        try setting.apply(value, spelled: name, &scratch)
        return scratch[keyPath: field]
    }

    fileprivate mutating func string(_ key: String) throws -> String? {
        guard let value = take(key) else { return nil }
        guard case .string(let text) = value.payload else {
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "must be text in quotes, not \(value.kindName)")
        }
        return text
    }

    /// Compiled to prove it is one, then kept as text: `Config` is `Equatable` and `Codable`, and a
    /// `Regex` is neither.
    fileprivate mutating func pattern(_ key: String) throws -> String? {
        guard let value = take(key) else { return nil }
        guard case .string(let text) = value.payload else {
            throw ConfigSyntaxError.badValue(
                line: value.line, key: key,
                message: "must be a regular expression in quotes, not \(value.kindName)")
        }
        do {
            _ = try Regex(text)
        } catch {
            // First line only: a regex parse error carries a multi-line caret diagram, and a config
            // diagnostic is one line naming one line.
            let complaint = String(describing: error)
                .split(whereSeparator: \.isNewline).first.map(String.init) ?? "unreadable"
            throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                             message: "is not a regular expression — \(complaint)")
        }
        return text
    }

    fileprivate mutating func windowRole(_ key: String) throws -> WindowRole? {
        guard let value = take(key) else { return nil }
        guard case .string(let text) = value.payload, let role = WindowRole(rawValue: text) else {
            let names = WindowRole.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
            throw ConfigSyntaxError.badValue(line: value.line, key: key, message: "must be one of \(names)")
        }
        return role
    }

    /// Always quoted: half the addresses aren't numeric, and the tenth is spelled `0`.
    fileprivate mutating func workspaceName(_ key: String) throws -> WorkspaceName? {
        guard let value = take(key) else { return nil }
        guard case .string(let text) = value.payload, let name = WorkspaceName(text) else {
            throw ConfigSyntaxError.badValue(
                line: value.line, key: key,
                message: "must be a workspace name in quotes — \"1\"-\"9\", \"0\", then \"a\"-\"z\"")
        }
        return name
    }
}
