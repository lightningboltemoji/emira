import EmiraConfig
import EmiraCore

// No I/O: the window owns the path, the atomic write and the watcher, so a draft can't disagree with
// the file on screen.

public struct Draft {

    public private(set) var baseline: ConfigDocument
    public private(set) var document: ConfigDocument

    /// Why the last edit didn't land, in the words `emira config set` would print.
    public private(set) var refusal: String?

    public init(_ text: String) throws {
        let document = try ConfigDocument(text)
        self.baseline = document
        self.document = document
    }

    public var config: Config { document.config }

    public var rendered: String { document.rendered }

    public var isDirty: Bool { document.rendered != baseline.rendered }

    public func value(of setting: Setting) -> TOMLValue {
        setting.value(in: config)
    }

    public func names(under table: String) -> [String] {
        document.names(under: table)
    }

    /// `.setting` is unset at the schema's default; `.key` at whatever the file says elsewhere, such as
    /// an `outer-gap-top` that matches `outer-gap`.
    public enum Edit {
        case setting(Setting, TOMLValue)
        /// A key of a bespoke surface, spelled as the file spells it.
        case key(String, TOMLValue)
        /// Removes the line and its trailing comment; not a return to a default, which a binding hasn't
        /// got.
        case unset(String)
        case rename(String, to: String)

        /// What a take is looked up by. A rename answers the new name, where the edited row now lives.
        public var key: String {
            switch self {
            case .setting(let setting, _):  return setting.key
            case .key(let key, _):          return key
            case .unset(let key):           return key
            case .rename(_, let newKey):    return newKey
            }
        }
    }

    /// A refused edit leaves the document as it was and says why in `refusal`.
    public mutating func apply(_ edit: Edit) {
        do {
            switch edit {
            case .setting(let setting, let value): try document.set(setting, to: value)
            case .key(let key, let value):         try document.setOrUnset(key, to: value)
            case .unset(let key):                  try document.remove(key)
            case .rename(let key, let newKey):     try document.rename(key, to: newKey)
            }
            refusal = nil
        } catch let error as ConfigSyntaxError {
            refusal = error.message
        } catch {
            refusal = "\(error)"
        }
    }

    public mutating func set(_ setting: Setting, to value: TOMLValue) {
        apply(.setting(setting, value))
    }

    public mutating func discard() {
        document = baseline
        refusal = nil
    }

    /// For a file changed underneath a draft with nothing unsaved in it.
    public mutating func reload(_ text: String) throws {
        let document = try ConfigDocument(text)
        self.baseline = document
        self.document = document
        self.refusal = nil
    }

    public mutating func saved() {
        baseline = document
    }
}
