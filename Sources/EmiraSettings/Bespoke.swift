import AppKit
import EmiraConfig
import EmiraCore

@MainActor
enum BespokeEditors {

    static func editor(for surface: Bespoke,
                       onChange: @escaping @MainActor (Draft.Edit) -> Void,
                       onHover: @escaping @MainActor (String) -> Void = { _ in })
        -> (any PanelRow)? {
        guard notEditable[surface.key] == nil else { return nil }
        let editor: any PanelRow
        switch surface.key {
        case "layout.outer-gap":
            editor = OuterGapsControl(surface: surface, onChange: onChange, onHover: onHover)
        case "keys":
            editor = KeysEditor(surface: surface, onChange: onChange, onHover: onHover)
        default:
            // Unreachable while `BespokeTests` passes.
            return nil
        }
        (editor.view as? RowView)?.onHover = { onHover(editor.key) }
        return editor
    }

    static func isEditable(_ surface: Bespoke) -> Bool { notEditable[surface.key] == nil }

    static let notEditable: [String: String] = [
        "window-rules": """
        Order in the file is precedence, so an editor has to move whole blocks — an API `ConfigDocument` \
        does not have, and deliberately: it splices single values, and `set` refuses a positional index \
        rather than making one public by accident.
        """,
        "drawer": """
        Each block overrides [drawers] for one drawer, so an editor needs a scope — this drawer or every \
        drawer — for the controls [drawers] already has, and `ConfigDocument` cannot yet splice a value \
        into an element of an array of tables.
        """,
        "display": """
        Each block overrides [layout] on one display, so an editor needs a scope — this display or \
        every display — for the controls [layout] already has, and `ConfigDocument` cannot yet splice \
        a value into an element of an array of tables.
        """,
    ]
}

@MainActor
final class OuterGapsControl: PanelRow {
    let key: String
    var view: NSView { row.view }

    /// In the order the help sentence names them, so the captions need no legend.
    private static let sides: [(caption: String, name: String, edge: KeyPath<EdgeInsets, Double>)] = [
        ("T", "top", \.top), ("L", "left", \.left),
        ("B", "bottom", \.bottom), ("R", "right", \.right),
    ]

    private let row: ControlRow
    private let fields: [NSTextField]
    private let onChange: @MainActor (Draft.Edit) -> Void

    static func key(ofSide name: String) -> String { "layout.outer-gap-\(name)" }

    init(surface: Bespoke, onChange: @escaping @MainActor (Draft.Edit) -> Void,
         onHover: @escaping @MainActor (String) -> Void = { _ in }) {
        self.key = surface.key
        self.onChange = onChange

        // Stacks rather than constraints across the well: four intrinsic widths that don't add up to it
        // would leave the row over-constrained.
        var fields: [NSTextField] = []
        var cells: [NSView] = []
        for (caption, name, _) in Self.sides {
            let label = NSTextField(labelWithString: caption)
            label.font = .systemFont(ofSize: 10, weight: .medium)
            label.textColor = .secondaryLabelColor

            let field = NSTextField()
            field.alignment = .right
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            field.toolTip = name.prefix(1).uppercased() + name.dropFirst()
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 44).isActive = true
            fields.append(field)

            let pair = NSStackView(views: [label, field])
            pair.orientation = .horizontal
            pair.spacing = 3
            pair.translatesAutoresizingMaskIntoConstraints = false

            let cell = RowView()
            cell.addSubview(pair)
            NSLayoutConstraint.activate([
                pair.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                pair.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                pair.topAnchor.constraint(equalTo: cell.topAnchor),
                pair.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
            ])
            cell.onHover = { onHover(Self.key(ofSide: name)) }
            cells.append(cell)
        }

        let well = NSStackView(views: cells)
        well.orientation = .horizontal
        well.distribution = .equalSpacing
        well.alignment = .centerY

        self.fields = fields
        row = ControlRow(label: surface.label, help: surface.help, well: well)
        for field in fields {
            field.target = self
            field.action = #selector(typed(_:))
        }
    }

    func show(_ draft: Draft) {
        let insets = draft.config.outerGaps
        for (field, side) in zip(fields, Self.sides) {
            // Never over the hand — `show` runs after every edit anywhere in the panel.
            guard field.currentEditor() == nil else { continue }
            field.stringValue = TOMLValue.number(insets[keyPath: side.edge]).spelled
        }
    }

    /// Always a per-side key: writing `outer-gap` would move the three edges nobody touched.
    @objc private func typed(_ sender: NSTextField) {
        guard let index = fields.firstIndex(of: sender) else { return }
        let key = Self.key(ofSide: Self.sides[index].name)
        let text = sender.stringValue.trimmingCharacters(in: .whitespaces)
        // Not a number: handed over as text, so the schema refuses it in its own words.
        guard let value = Double(text) else { return onChange(.key(key, .string(text))) }
        onChange(.key(key, .number(value)))
    }
}
