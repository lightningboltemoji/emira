import EmiraCore

extension ConfigSchema {

    public static func summary(of config: Config) -> String {
        let width = settings.map(\.name.count).max() ?? 0
        var lines: [String] = []
        var table: String?
        for setting in settings {
            if setting.table != table {
                table = setting.table
                if !lines.isEmpty { lines.append("") }
                lines.append("[\(setting.table)]")
            }
            let padding = String(repeating: " ", count: width - setting.name.count + 2)
            lines.append("  \(setting.name)\(padding)\(setting.value(in: config).spelled)")
        }
        return lines.joined(separator: "\n")
    }
}

extension Setting {

    public func explanation(in config: Config) -> String {
        var lines = ["\(key) — \(label)", "  \(help)"]
        if let legend = kind.legend { lines.append("  \(legend)") }
        lines.append("")
        lines.append("  default  \(defaultValue.spelled)")
        lines.append("  current  \(value(in: config).spelled)")
        return lines.joined(separator: "\n")
    }
}
