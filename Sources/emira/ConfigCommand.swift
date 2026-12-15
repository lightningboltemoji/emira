import Foundation
import EmiraCore
import EmiraConfig

enum ConfigCommand {

    /// `config override`'s signature is too long for the column, so its sentence goes under it.
    static var usage: String {
        let file = """
          config check                Check the config file; print the diagnostic, if any.
          config explain [<key>]      What a setting is, what it may be, and what it is now.
          config get <key>            Print one setting's current value.
          config set <key> <value>    Write one setting. The daemon picks it up on its own.
        """
        guard let sent = Vocabulary.verb(named: name) else { return file }
        return file + "\n  \(sent.signature)\n" + String(repeating: " ", count: 30) + sent.summary
    }

    static let name = "config"

    static func run(_ words: [String]) -> Int32 {
        guard let subcommand = words.first else {
            print(usage)
            return ExitCode.usage
        }
        let arguments = Array(words.dropFirst())
        switch subcommand {
        case "check":   return check(arguments)
        case "explain": return explain(arguments)
        case "get":     return get(arguments)
        case "set":     return set(arguments)
        default:
            complain("'\(subcommand)' is not something 'emira config' does")
            complain("run 'emira --help' for the list")
            return ExitCode.usage
        }
    }

    private static func check(_ arguments: [String]) -> Int32 {
        guard arguments.isEmpty else { return tooMany("config check") }
        guard FileManager.default.fileExists(atPath: path) else {
            complain("no file at \(path) — every setting is at its default")
            return ExitCode.success
        }
        return load() == nil ? ExitCode.failure : ExitCode.success
    }

    private static func explain(_ arguments: [String]) -> Int32 {
        guard arguments.count <= 1 else { return tooMany("config explain [<key>]") }
        guard let config = load() else { return ExitCode.failure }
        guard let key = arguments.first else {
            print(ConfigSchema.summary(of: config))
            return ExitCode.success
        }
        guard let setting = ConfigSchema.setting(for: key) else { return unknown(key) }
        print(setting.explanation(in: config))
        return ExitCode.success
    }

    /// Spelled as the file spells it, so what `get` prints `set` takes.
    private static func get(_ arguments: [String]) -> Int32 {
        guard !arguments.isEmpty else { return tooFew("config get <key>") }
        guard arguments.count == 1 else { return tooMany("config get <key>") }
        guard let setting = ConfigSchema.setting(for: arguments[0]) else { return unknown(arguments[0]) }
        guard let config = load() else { return ExitCode.failure }
        print(setting.value(in: config).spelled)
        return ExitCode.success
    }

    private static func set(_ arguments: [String]) -> Int32 {
        guard arguments.count >= 2 else { return tooFew("config set <key> <value>") }
        let key = arguments[0]
        guard let setting = ConfigSchema.setting(for: key) else { return unknown(key) }

        let value: TOMLValue
        do {
            // The argument's words rejoined: `set layout.width-presets 0.5 1` is one list, and a shell
            // that split it on spaces did not mean two arguments.
            value = try setting.value(from: arguments.dropFirst().joined(separator: " "))
        } catch let error as ConfigSyntaxError {
            complain(error.message)                 // no line: this value came from an argument
            return ExitCode.usage
        } catch {
            complain("\(error)")
            return ExitCode.usage
        }

        guard var document = document() else { return ExitCode.failure }
        do {
            try document.set(setting, to: value)
            try save(document.rendered)
            return ExitCode.success
        } catch let error as ConfigSyntaxError {
            complain(diagnostic(error))
            return ExitCode.failure
        } catch {
            complain("\(path): \(error.localizedDescription)")
            return ExitCode.failure
        }
    }

    private static var path: String { Config.defaultPath() }

    private static func text() throws -> String {
        guard FileManager.default.fileExists(atPath: path) else { return "" }
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    /// `nil` once the file's diagnostic is printed. `refusal` is the extra sentence a write owes: what
    /// wasn't done.
    private static func reading<T>(refusal: String? = nil, _ read: (String) throws -> T) -> T? {
        do {
            return try read(try text())
        } catch let error as ConfigSyntaxError {
            complain(diagnostic(error))
            refusal.map(complain)
            return nil
        } catch {
            complain("\(path): \(error.localizedDescription)")
            return nil
        }
    }

    private static func load() -> Config? { reading(Config.parse) }

    /// A file emira can't read it mustn't write: an edit is a splice, and the rest is the user's work.
    private static func document() -> ConfigDocument? {
        reading(refusal: "nothing written — fix that line first, so an edit isn't made blind") {
            try ConfigDocument($0)
        }
    }

    private static func save(_ text: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        if !directory.isEmpty {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }
        try Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private static func diagnostic(_ error: ConfigSyntaxError) -> String {
        "\(path):\(error.line): \(error.message)"
    }

    /// The file's own complaint, so an unknown key reads the same wherever it came from.
    private static func unknown(_ key: String) -> Int32 {
        complain(ConfigSyntaxError.unknownKey(line: 0, key: key).message)
        complain("run 'emira config explain' for every setting emira has")
        return ExitCode.usage
    }

    private static func tooMany(_ signature: String) -> Int32 {
        complain("too many arguments — usage: emira \(signature)")
        return ExitCode.usage
    }

    private static func tooFew(_ signature: String) -> Int32 {
        complain("not enough arguments — usage: emira \(signature)")
        return ExitCode.usage
    }
}
