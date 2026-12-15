extension ConfigSchema {

    public static var document: String {
        var tables: [(header: String, entries: [String])] = []
        for setting in settings {
            let header = "[\(setting.table)]"
            if tables.last?.header != header { tables.append((header, [])) }
            tables[tables.endIndex - 1].entries.append(entry(setting))
            // A surface written straight after this key: `outer-gap` follows `window-gap`.
            for surface in bespoke where surface.after == setting.key {
                tables[tables.endIndex - 1].entries.append(surface.documentation)
            }
        }
        // One written inside a table but after everything in it; one that opens a header of its own
        // falls through to `blocks` below.
        for surface in bespoke where surface.after == nil {
            guard let table = surface.table,
                  let i = tables.firstIndex(where: { $0.header == "[\(table)]" })
            else { continue }
            tables[i].entries.append(surface.documentation)
        }
        let generated = tables.map { ([$0.header] + $0.entries).joined(separator: "\n\n") }
        let blocks = bespoke.filter { $0.table == nil }.map(\.documentation)
        return ([preamble] + generated + blocks).joined(separator: "\n\n") + "\n"
    }

    private static func entry(_ setting: Setting) -> String {
        let notes = [setting.help] + [setting.kind.legend].compactMap { $0 }
        return (notes.flatMap(comment) + ["\(TOMLTable.spell(key: setting.name)) = "
                                       + "\(setting.defaultValue.spelled)"]).joined(separator: "\n")
    }

    /// `text` as `#` comment lines, wrapped to the width the rest of the tree is written at.
    private static func comment(_ text: String) -> [String] {
        var lines: [String] = []
        var line = "#"
        for word in text.split(separator: " ") {
            if line.count + word.count + 1 > 96 {
                lines.append(line)
                line = "#"
            }
            line += " " + word
        }
        return lines + [line]
    }

    private static let preamble = """
    # Every setting emira has, at its default — so a file that says none of this says exactly this.
    # Write down only what you disagree with: an absent key keeps its default, and a key emira does not
    # know is an error naming its line rather than a setting that quietly does nothing.
    #
    # Generated from the schema (`ConfigSchema.document`), and pinned by a test. Don't edit it by hand.
    """
}
