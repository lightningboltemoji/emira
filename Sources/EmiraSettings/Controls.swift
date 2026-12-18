import AppKit
import EmiraConfig

// A control never writes its own value back: it shows what the draft holds, so a refused edit can't
// leave the widget out of step with the file.

@MainActor
protocol PanelRow: AnyObject {
    /// Spelled as the file spells it: takes are looked up by it, and hovers report it.
    var key: String { get }
    var view: NSView { get }
    func show(_ draft: Draft)
}

@MainActor
protocol SettingControl: PanelRow {
    var setting: Setting { get }
}

extension SettingControl {
    var key: String { setting.key }
}

/// The one `switch` over `Setting.Kind` in the package, so a new case is a compile error here and
/// nowhere else.
@MainActor
enum ControlFactory {
    static func control(for setting: Setting,
                        onChange: @escaping @MainActor (Draft.Edit) -> Void,
                        onDrag: @escaping @MainActor (Bool) -> Void,
                        onHover: @escaping @MainActor (String) -> Void = { _ in })
        -> any SettingControl {
        let control: any SettingControl
        switch setting.kind {
        case .toggle:
            control = ToggleControl(setting: setting, onChange: onChange)
        case .number(let bound, let unit):
            control = NumberControl(setting: setting, bound: bound, unit: unit,
                                    onChange: onChange, onDrag: onDrag)
        case .choice(let words):
            control = ChoiceControl(setting: setting, words: words, onChange: onChange)
        case .sizeList:
            control = SizeListControl(setting: setting, onChange: onChange)
        }
        // From the row rather than the widget, so the whole line is the target.
        (control.view as? RowView)?.onHover = { onHover(control.key) }
        return control
    }
}

/// Reports only entering: leaving holds the last take, so nothing moves as the pointer heads out of the
/// panel.
@MainActor
final class RowView: NSView {
    var onHover: (@MainActor () -> Void)?

    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?() }
}

@MainActor
final class ControlRow {
    let view = RowView()
    private let label = NSTextField(labelWithString: "")
    private let help = NSTextField(labelWithString: "")

    static let wellWidth: CGFloat = 260
    static let height: CGFloat = 46

    convenience init(_ setting: Setting, well: NSView) {
        self.init(label: setting.label, help: setting.help, well: well)
    }

    init(label labelText: String, help helpText: String, well: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false

        label.stringValue = labelText
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false

        help.stringValue = helpText
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        help.lineBreakMode = .byWordWrapping
        help.maximumNumberOfLines = 2
        help.translatesAutoresizingMaskIntoConstraints = false

        well.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        view.addSubview(help)
        view.addSubview(well)

        NSLayoutConstraint.activate([
            view.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.height),

            label.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            label.trailingAnchor.constraint(lessThanOrEqualTo: well.leadingAnchor, constant: -16),

            help.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            help.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 1),
            help.trailingAnchor.constraint(lessThanOrEqualTo: well.leadingAnchor, constant: -16),
            help.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -4),

            well.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            well.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            well.widthAnchor.constraint(equalToConstant: Self.wellWidth),
        ])
    }
}

// `.toggle`

@MainActor
final class ToggleControl: SettingControl {
    let setting: Setting
    var view: NSView { row.view }

    private let row: ControlRow
    private let control = NSSwitch()
    private let onChange: @MainActor (Draft.Edit) -> Void

    init(setting: Setting, onChange: @escaping @MainActor (Draft.Edit) -> Void) {
        self.setting = setting
        self.onChange = onChange
        let well = NSView()
        control.translatesAutoresizingMaskIntoConstraints = false
        well.addSubview(control)
        NSLayoutConstraint.activate([
            control.trailingAnchor.constraint(equalTo: well.trailingAnchor),
            control.centerYAnchor.constraint(equalTo: well.centerYAnchor),
            well.heightAnchor.constraint(equalTo: control.heightAnchor),
        ])
        row = ControlRow(setting, well: well)
        control.target = self
        control.action = #selector(flipped)
    }

    func show(_ draft: Draft) {
        control.state = draft.value(of: setting).spelled == "true" ? .on : .off
    }

    @objc private func flipped() {
        onChange(.setting(setting, .bool(control.state == .on)))
    }
}

// `.number(bound, unit)`

@MainActor
final class NumberControl: SettingControl {
    let setting: Setting
    var view: NSView { row.view }

    private let row: ControlRow
    private let slider = NSSlider()
    private let field = NSTextField()
    private let bound: Setting.Bound
    private let onChange: @MainActor (Draft.Edit) -> Void
    private let onDrag: @MainActor (Bool) -> Void

    init(setting: Setting, bound: Setting.Bound, unit: Setting.Unit,
         onChange: @escaping @MainActor (Draft.Edit) -> Void,
         onDrag: @escaping @MainActor (Bool) -> Void) {
        self.setting = setting
        self.bound = bound
        self.onChange = onChange
        self.onDrag = onDrag

        let (floor, ceiling) = Self.range(bound: bound, unit: unit, default: setting.defaultValue)
        slider.minValue = floor
        slider.maxValue = ceiling
        slider.isContinuous = true
        slider.translatesAutoresizingMaskIntoConstraints = false

        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        field.translatesAutoresizingMaskIntoConstraints = false

        let well = NSView()
        well.addSubview(slider)
        well.addSubview(field)
        NSLayoutConstraint.activate([
            slider.leadingAnchor.constraint(equalTo: well.leadingAnchor),
            slider.centerYAnchor.constraint(equalTo: well.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: slider.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: well.trailingAnchor),
            field.centerYAnchor.constraint(equalTo: well.centerYAnchor),
            field.widthAnchor.constraint(equalToConstant: 58),
            well.heightAnchor.constraint(equalTo: field.heightAnchor),
        ])

        row = ControlRow(setting, well: well)
        slider.target = self
        slider.action = #selector(slid)
        field.target = self
        field.action = #selector(typed)
    }

    /// The schema gives a floor and never a ceiling, so the slider's top is scaled off the default and
    /// the field reaches past it.
    private static func range(bound: Setting.Bound, unit: Setting.Unit,
                              default value: TOMLValue) -> (Double, Double) {
        let floor: Double
        switch bound {
        case .atLeast(let minimum):   floor = minimum
        case .greaterThan(let below): floor = below
        }
        let current = Double(value.spelled) ?? 0
        let ceiling: Double
        switch unit {
        case .points:  ceiling = max(floor + 40, current * 5)
        case .seconds: ceiling = max(floor + 0.5, current * 5)
        case .bare, .size: ceiling = max(floor + 1, current * 4)
        }
        return (floor, ceiling)
    }

    func show(_ draft: Draft) {
        let value = Double(draft.value(of: setting).spelled) ?? 0
        // A value typed past the slider's top stretches it rather than being clamped by it.
        if value > slider.maxValue { slider.maxValue = value }
        slider.doubleValue = value
        // Never over the hand — `show` runs after every edit anywhere in the panel.
        guard field.currentEditor() == nil else { return }
        field.stringValue = TOMLValue.number(value).spelled
    }

    @objc private func slid() {
        let value = Self.rounded(slider.doubleValue, bound: bound)
        field.stringValue = TOMLValue.number(value).spelled
        onChange(.setting(setting, .number(value)))
        // `isContinuous` gives no phase, so the drag is bracketed by the event that started it.
        onDrag(NSApp.currentEvent?.type == .leftMouseDragged)
    }

    @objc private func typed() {
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        // Not a number: handed over as text, so the schema refuses it in its own words.
        guard let value = Double(text) else { return onChange(.setting(setting, .string(text))) }
        onChange(.setting(setting, .number(value)))
    }

    /// So the file gets `7` rather than `7.4183`, while `0.05` stays reachable.
    private static func rounded(_ value: Double, bound: Setting.Bound) -> Double {
        let step = value.magnitude >= 10 ? 1.0 : (value.magnitude >= 1 ? 0.1 : 0.01)
        let snapped = (value / step).rounded() * step
        // Never below the floor, and never *on* an exclusive one.
        switch bound {
        case .atLeast(let minimum):
            return max(snapped, minimum)
        case .greaterThan(let below):
            return snapped > below ? snapped : below + step
        }
    }
}

// `.choice([String])`

@MainActor
final class ChoiceControl: SettingControl {
    let setting: Setting
    var view: NSView { row.view }

    private let row: ControlRow
    private let words: [String]
    private let segmented: NSSegmentedControl?
    private let popUp: NSPopUpButton?
    private let onChange: @MainActor (Draft.Edit) -> Void

    static let segmentLimit = 4

    /// Segments while the words fit the well at their own widths, and a pop-up past four words or past
    /// the well: a segment that truncates its word hides the choice it offers.
    static func segments(_ words: [String]) -> Bool {
        guard words.count <= segmentLimit else { return false }
        let probe = NSSegmentedControl(labels: words, trackingMode: .selectOne, target: nil, action: nil)
        probe.segmentDistribution = .fit
        return probe.intrinsicContentSize.width <= ControlRow.wellWidth
    }

    init(setting: Setting, words: [String],
         onChange: @escaping @MainActor (Draft.Edit) -> Void) {
        self.setting = setting
        self.words = words
        self.onChange = onChange

        let well = NSView()
        if Self.segments(words) {
            let control = NSSegmentedControl(labels: words, trackingMode: .selectOne,
                                             target: nil, action: nil)
            control.segmentDistribution = .fillEqually
            control.translatesAutoresizingMaskIntoConstraints = false
            segmented = control
            popUp = nil
            well.addSubview(control)
            NSLayoutConstraint.activate([
                control.leadingAnchor.constraint(equalTo: well.leadingAnchor),
                control.trailingAnchor.constraint(equalTo: well.trailingAnchor),
                control.centerYAnchor.constraint(equalTo: well.centerYAnchor),
                well.heightAnchor.constraint(equalTo: control.heightAnchor),
            ])
        } else {
            let control = NSPopUpButton()
            control.addItems(withTitles: words)
            control.translatesAutoresizingMaskIntoConstraints = false
            popUp = control
            segmented = nil
            well.addSubview(control)
            NSLayoutConstraint.activate([
                control.trailingAnchor.constraint(equalTo: well.trailingAnchor),
                control.centerYAnchor.constraint(equalTo: well.centerYAnchor),
                well.heightAnchor.constraint(equalTo: control.heightAnchor),
            ])
        }
        row = ControlRow(setting, well: well)
        segmented?.target = self
        segmented?.action = #selector(picked)
        popUp?.target = self
        popUp?.action = #selector(picked)
    }

    func show(_ draft: Draft) {
        // The file spells a word in quotes; the vocabulary does not.
        let spelled = draft.value(of: setting).spelled.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard let index = words.firstIndex(of: spelled) else { return }
        segmented?.selectedSegment = index
        popUp?.selectItem(at: index)
    }

    @objc private func picked() {
        let index = segmented?.selectedSegment ?? popUp?.indexOfSelectedItem ?? -1
        guard words.indices.contains(index) else { return }
        onChange(.setting(setting, .string(words[index])))
    }
}

// `.sizeList`

@MainActor
final class SizeListControl: SettingControl {
    let setting: Setting
    var view: NSView { row.view }

    private let row: ControlRow
    private let field = NSTextField()
    private let onChange: @MainActor (Draft.Edit) -> Void

    init(setting: Setting, onChange: @escaping @MainActor (Draft.Edit) -> Void) {
        self.setting = setting
        self.onChange = onChange

        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        field.placeholderString = Self.list(setting.defaultValue)
        field.translatesAutoresizingMaskIntoConstraints = false

        let well = NSView()
        well.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: well.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: well.trailingAnchor),
            field.centerYAnchor.constraint(equalTo: well.centerYAnchor),
            well.heightAnchor.constraint(equalTo: field.heightAnchor),
        ])
        row = ControlRow(setting, well: well)
        field.target = self
        field.action = #selector(typed)
    }

    func show(_ draft: Draft) {
        // Never over the hand: writing `stringValue` into a field being edited resets the insertion
        // point, and `show` runs after *every* edit anywhere in the panel.
        guard field.currentEditor() == nil else { return }
        // `shown` is remembered so a commit that changed nothing writes nothing: without that, clicking
        // in and out of the field would round the file's own numbers.
        let spelled = Self.list(draft.value(of: setting))
        field.stringValue = spelled
        shown = spelled
    }

    private var shown = ""

    /// Without its brackets, and shortened: a third spells as seventeen digits.
    private static func list(_ value: TOMLValue) -> String {
        value.spelled
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .split(separator: ",")
            .map { short($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: ", ")
    }

    private static func short(_ text: String) -> String {
        guard let value = Double(text) else { return text }
        return TOMLValue.number((value * 10_000).rounded() / 10_000).spelled
    }

    @objc private func typed() {
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard text != shown else { return }

        let tokens = text.split(whereSeparator: { $0 == "," || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let numbers = tokens.compactMap(Double.init)

        // All or nothing: dropping what didn't parse would turn `1/3, 0.5` into a one-rung cycle. The
        // offending token goes over as text inside the list, so the schema refuses the element rather
        // than the value's type.
        guard !tokens.isEmpty, numbers.count == tokens.count else {
            return onChange(.setting(setting, .array(tokens.map { Double($0).map(TOMLValue.number) ?? .string($0) })))
        }
        onChange(.setting(setting, .array(numbers.map { .number($0) })))
    }
}
