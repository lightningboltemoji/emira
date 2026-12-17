import AppKit
import EmiraConfig
import EmiraCore

@MainActor
final class KeysEditor: PanelRow {
    let key: String
    var view: NSView { container }

    /// The words are `ConfigSchema.keysBlock`'s own.
    static let emptyState = """
    Nothing is bound yet. Registering a hotkey takes that chord from every other app on the machine, \
    so emira binds none of them until you say so.
    """

    private let container = RowView()
    private let empty = NSTextField(labelWithString: KeysEditor.emptyState)
    private let list = NSStackView()
    private let add = NSButton()

    private let onChange: @MainActor (Draft.Edit) -> Void
    private let onHover: @MainActor (String) -> Void

    /// In file order, and readable so a test can see what was built.
    private(set) var rows: [BindingRow] = []
    /// The half-built binding, held here because `[keys]` can't hold a chord with no command.
    private(set) var composer: BindingRow?

    private var bound: [KeyChord] = []

    /// Where each chord is written, which needn't be its canonical spelling: an edit to a line the file
    /// doesn't carry does nothing.
    private var written: [KeyChord: String] = [:]

    init(surface: Bespoke, onChange: @escaping @MainActor (Draft.Edit) -> Void,
         onHover: @escaping @MainActor (String) -> Void = { _ in }) {
        self.key = surface.key
        self.onChange = onChange
        self.onHover = onHover

        container.translatesAutoresizingMaskIntoConstraints = false

        empty.font = .systemFont(ofSize: 11)
        empty.textColor = .secondaryLabelColor
        empty.lineBreakMode = .byWordWrapping
        empty.maximumNumberOfLines = 3
        empty.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(empty)

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = BindingRow.spacing
        list.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(list)

        add.title = "Add a binding"
        add.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: nil)
        add.imagePosition = .imageLeading
        // `.rounded` rather than `.inline`, which leaves no room between the symbol and the text.
        add.bezelStyle = .rounded
        add.controlSize = .small
        add.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(add)

        // Collapsed rather than hidden, since a hidden label keeps its height; the gap under it goes too.
        emptyHeight = empty.heightAnchor.constraint(equalToConstant: 0)
        addGap = add.topAnchor.constraint(equalTo: empty.bottomAnchor, constant: 0)
        // The button sits above the list, where the tab opens, with the row it opens directly beneath:
        // below a long list nobody would reach it.
        NSLayoutConstraint.activate([
            empty.topAnchor.constraint(equalTo: container.topAnchor),
            empty.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            addGap,
            add.leadingAnchor.constraint(equalTo: container.leadingAnchor),

            list.topAnchor.constraint(equalTo: add.bottomAnchor, constant: 10),
            list.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        add.target = self
        add.action = #selector(addPressed)
    }

    private var emptyHeight: NSLayoutConstraint!
    private var addGap: NSLayoutConstraint!

    private func showEmptyState(_ shown: Bool) {
        empty.isHidden = !shown
        emptyHeight.isActive = !shown
        addGap.constant = shown ? 8 : 0
    }

    func show(_ draft: Draft) {
        let bindings = draft.config.keys
        bound = bindings.map(\.chord)
        written = Dictionary(
            draft.names(under: "keys").compactMap { name in
                (try? KeyChord.parse(name)).map { ($0, "keys.\(name)") }
            }, uniquingKeysWith: { first, _ in first })
        reconcile(bindings)
        showEmptyState(bindings.isEmpty && composer == nil)
    }

    private func key(for chord: KeyChord) -> String {
        written[chord] ?? "keys.\(chord)"
    }

    // Reconciliation
    //
    // Chord first, then position: a row keeps its binding while the chord stands, and a retyped chord
    // keeps its row rather than having one rebuilt under the hand.

    private func reconcile(_ bindings: [KeyBinding]) {
        var spare = rows
        var matched = [BindingRow?](repeating: nil, count: bindings.count)

        // Pass one: the rows whose chord did not move.
        for (index, binding) in bindings.enumerated() {
            guard let found = spare.firstIndex(where: { $0.chord == binding.chord }) else { continue }
            matched[index] = spare.remove(at: found)
        }
        // Pass two: whatever is left, in order — a chord *retyped*, which is one row and not two.
        for index in bindings.indices where matched[index] == nil {
            matched[index] = spare.isEmpty ? nil : spare.removeFirst()
        }

        rows = zip(bindings, matched).map { binding, existing in
            let row = existing ?? makeRow()
            row.show(binding)
            return row
        }
        restack()
    }

    private func makeRow() -> BindingRow {
        let row = BindingRow()
        row.onChord = { [weak self, weak row] chord in self?.chordTyped(chord, on: row) }
        row.onSpelling = { [weak self, weak row] spelling in self?.commandPicked(spelling, on: row) }
        row.onRemove = { [weak self, weak row] in self?.removePressed(row) }
        row.onHover = { [weak self, weak row] in
            guard let self, let row, let chord = row.chord else { return }
            onHover(key(for: chord))
        }
        return row
    }

    /// `insertArrangedSubview(_:at:)` moves an arranged view without taking it out of the hierarchy,
    /// which would end any edit inside it. Only an arriving row is constrained.
    private func restack() {
        let wanted = ([composer].compactMap { $0 } + rows).map(\.view)
        guard wanted != list.arrangedSubviews else { return }
        for view in list.arrangedSubviews where !wanted.contains(view) {
            view.removeFromSuperview()
        }
        for (index, view) in wanted.enumerated() {
            let arrived = view.superview == nil
            guard arrived || list.arrangedSubviews.firstIndex(of: view) != index else { continue }
            list.insertArrangedSubview(view, at: index)
            guard arrived else { continue }
            view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
    }

    // What a row asks for

    private func chordTyped(_ chord: KeyChord, on row: BindingRow?) {
        guard let row else { return }
        let clash = rows.first { $0 !== row && $0.chord == chord }
        guard clash == nil else {
            row.markConflict(true)
            clash?.markConflict(true)
            return
        }
        for other in rows { other.markConflict(false) }

        if row === composer {
            composer?.take(chord: chord)
            commitComposerIfComplete()
            return
        }
        guard let old = row.chord, old != chord else { return }
        onChange(.rename(key(for: old), to: "keys.\(chord)"))
    }

    private func commandPicked(_ spelling: String, on row: BindingRow?) {
        guard let row else { return }
        if row === composer {
            composer?.take(spelling: spelling)
            commitComposerIfComplete()
            return
        }
        guard let chord = row.chord else { return }
        onChange(.key(key(for: chord), .string(spelling)))
    }

    private func removePressed(_ row: BindingRow?) {
        guard let row else { return }
        if row === composer {
            // Said rather than left to deallocation: the monitor comes out when the row it belongs to
            // is discarded, not whenever the last reference to it happens to go.
            row.stopListening()
            composer = nil
            restack()
            showEmptyState(rows.isEmpty)
            return
        }
        guard let chord = row.chord else { return }
        onChange(.unset(key(for: chord)))
    }

    // The composer

    @objc private func addPressed() {
        guard composer == nil else {
            reveal(composer)
            composer?.record()
            return
        }
        let row = makeRow()
        row.beginComposing()
        composer = row
        showEmptyState(false)
        restack()
        reveal(row)
        row.record()
    }

    private func reveal(_ row: BindingRow?) {
        guard let row else { return }
        row.view.enclosingScrollView?.documentView?.layoutSubtreeIfNeeded()
        row.view.scrollToVisible(row.view.bounds)
    }

    private func commitComposerIfComplete() {
        guard let row = composer, let chord = row.chord, let spelling = row.spelling else { return }
        guard !bound.contains(chord) else { return row.markConflict(true) }
        composer = nil
        // Into `rows` before the edit travels, so reconciliation matches it by chord rather than
        // building a fresh row under the hand.
        rows.append(row)
        restack()
        onChange(.key("keys.\(chord)", .string(spelling)))
        // It lands where the file puts it, often the far end of the list, so it's followed there.
        reveal(row)
    }
}

@MainActor
final class BindingRow {
    static let spacing: CGFloat = 10

    var view: NSView { row }

    var onChord: (@MainActor (KeyChord) -> Void)?
    var onSpelling: (@MainActor (String) -> Void)?
    var onRemove: (@MainActor () -> Void)?
    var onHover: (@MainActor () -> Void)? {
        get { row.onHover }
        set { row.onHover = newValue }
    }

    private(set) var chord: KeyChord?
    private(set) var spelling: String?

    private let row = RowView()
    private let chordBubble = ChordBubble()
    private let commandBubble = CommandBubble()
    private let summary = NSTextField(labelWithString: "")
    private let remove = NSButton()
    /// The sentence when nothing is being recorded, held so the chord bubble can borrow the line.
    private var resting = ""

    init() {
        row.translatesAutoresizingMaskIntoConstraints = false

        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.translatesAutoresizingMaskIntoConstraints = false

        remove.image = NSImage(systemSymbolName: "minus.circle",
                               accessibilityDescription: "Remove this binding")
        remove.bezelStyle = .accessoryBar
        remove.isBordered = false
        remove.translatesAutoresizingMaskIntoConstraints = false

        for child in [chordBubble, commandBubble, summary, remove] as [NSView] {
            row.addSubview(child)
        }

        NSLayoutConstraint.activate([
            chordBubble.topAnchor.constraint(equalTo: row.topAnchor),
            chordBubble.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            chordBubble.widthAnchor.constraint(equalToConstant: ChordBubble.width),

            commandBubble.topAnchor.constraint(equalTo: row.topAnchor),
            commandBubble.leadingAnchor.constraint(equalTo: chordBubble.trailingAnchor, constant: 10),
            commandBubble.trailingAnchor.constraint(equalTo: remove.leadingAnchor, constant: -8),
            commandBubble.heightAnchor.constraint(equalTo: chordBubble.heightAnchor),

            remove.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            remove.centerYAnchor.constraint(equalTo: chordBubble.centerYAnchor),

            summary.topAnchor.constraint(equalTo: chordBubble.bottomAnchor, constant: 3),
            summary.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 4),
            summary.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            summary.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ])

        chordBubble.onChord = { [weak self] chord in self?.onChord?(chord) }
        chordBubble.onListening = { [weak self] listening, sentence in
            self?.summary.stringValue = listening ? sentence : (self?.resting ?? "")
        }
        commandBubble.onSpelling = { [weak self] spelling in self?.onSpelling?(spelling) }
        remove.target = self
        remove.action = #selector(removePressed)
    }

    func show(_ binding: KeyBinding) {
        chord = binding.chord
        spelling = binding.spelling
        chordBubble.show(binding.chord)
        commandBubble.show(binding.spelling)
        resting = commandBubble.summary
        summary.stringValue = resting
        markConflict(false)
    }

    /// Its `⊖` discards the row rather than unsetting anything.
    func beginComposing() {
        chord = nil
        spelling = nil
        chordBubble.show(nil)
        commandBubble.show(nil)
        resting = "Press a combination, or build one from the chips — then pick what it does."
        summary.stringValue = resting
        remove.toolTip = "Discard"
    }

    func take(chord: KeyChord) {
        self.chord = chord
        chordBubble.show(chord)
        markConflict(false)
    }

    func take(spelling: String) {
        self.spelling = spelling
        commandBubble.show(spelling)
        resting = commandBubble.summary
        summary.stringValue = resting
    }

    func record() { chordBubble.record() }

    func stopListening() { chordBubble.stopListening() }

    var isListening: Bool { chordBubble.isListening }

    /// Unmarking restores the row's sentence itself: a clash resolved on another row brings no draft
    /// round trip here.
    func markConflict(_ marked: Bool) {
        chordBubble.markConflict(marked)
        summary.stringValue = marked ? "That combination is already bound." : resting
    }

    @objc private func removePressed() { onRemove?() }
}

// The chord half
//
// Recording is a state the bubble wears, not one it disappears into: the chips and the key popup stay
// live, so a chord can always be built by hand. Touching either ends recording, or a press arriving
// afterwards would overwrite what was clicked.

@MainActor
final class ChordBubble: NSView {
    /// Five chips, the key popup and the record dot; a few points short and the popup hides the dot.
    static let width: CGFloat = 296
    static let height: CGFloat = 30
    static let chipWidth: CGFloat = 24

    var onChord: (@MainActor (KeyChord) -> Void)?
    var onListening: (@MainActor (Bool, String) -> Void)?

    /// Starting one stops the other: two local monitors would race for the same keystrokes.
    private static weak var listening: ChordBubble?

    private let chips: [(modifier: KeyModifiers, button: NSButton)]
    private let keyPopUp = PressReportingPopUpButton()
    private let dot = NSButton()
    private let recorder = ChordRecorder()

    /// The popup's index is into this, never `Key.allCases`: the popup carries separators and headings.
    private var offered: [Key?] = []
    private var modifiers: KeyModifiers = []
    private var key: Key?

    override init(frame: NSRect) {
        chips = KeyModifiers.canonical.map { entry in
            let button = NSButton(title: Keycap.glyph(for: entry.modifier), target: nil, action: nil)
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .recessed
            button.controlSize = .small
            button.toolTip = entry.word
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: ChordBubble.chipWidth).isActive = true
            return (entry.modifier, button)
        }
        super.init(frame: frame)

        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = SettingsStyle.slabEdge
        translatesAutoresizingMaskIntoConstraints = false

        buildKeyPopUp()
        keyPopUp.controlSize = .small
        keyPopUp.translatesAutoresizingMaskIntoConstraints = false
        keyPopUp.widthAnchor.constraint(equalToConstant: 118).isActive = true

        dot.bezelStyle = .accessoryBar
        dot.isBordered = false
        dot.translatesAutoresizingMaskIntoConstraints = false

        let well = NSStackView(views: chips.map(\.button) + [keyPopUp])
        well.orientation = .horizontal
        well.spacing = 2
        well.alignment = .centerY
        well.translatesAutoresizingMaskIntoConstraints = false
        addSubview(well)
        addSubview(dot)

        self.well = well
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            well.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            well.centerYAnchor.constraint(equalTo: centerYAnchor),
            well.trailingAnchor.constraint(equalTo: dot.leadingAnchor, constant: -6),

            dot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        for chip in chips {
            chip.button.target = self
            chip.button.action = #selector(chipFlipped)
        }
        refreshDot(listening: false)
        keyPopUp.target = self
        keyPopUp.action = #selector(keyPicked)
        // **On the way down, not on selection.** The menu runs its own event loop, so a recorder still
        // installed while it is open would be swallowing the arrow keys used to walk it.
        keyPopUp.onPress = { [weak self] in self?.handTookOver() }
        dot.target = self
        dot.action = #selector(dotPressed)
    }

    private var well: NSStackView!

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    convenience init() { self.init(frame: .zero) }

    private func buildKeyPopUp() {
        keyPopUp.removeAllItems()
        offered = []
        keyPopUp.menu?.addItem(withTitle: "Key…", action: nil, keyEquivalent: "")
        offered.append(nil)
        for (group, keys) in Keycap.groups {
            keyPopUp.menu?.addItem(.separator())
            offered.append(nil)
            let heading = NSMenuItem(title: group.rawValue, action: nil, keyEquivalent: "")
            heading.isEnabled = false
            keyPopUp.menu?.addItem(heading)
            offered.append(nil)
            for key in keys {
                keyPopUp.menu?.addItem(withTitle: Keycap.label(for: key), action: nil, keyEquivalent: "")
                offered.append(key)
            }
        }
    }

    /// Never emits: a control that reported its own `show` would loop.
    func show(_ chord: KeyChord?) {
        stopRecording()
        modifiers = chord?.modifiers ?? []
        key = chord?.key
        refreshChips()
        keyPopUp.selectItem(at: offered.firstIndex(of: key) ?? 0)
    }

    /// Tinted as well as toggled: a recessed button's on state is a shade from its off state. A held chip
    /// gets an accent fill, so its ink is `alternateSelectedControlTextColor` rather than the accent; an
    /// unheld one is `secondaryLabelColor`, since tertiary is lost on a dark panel.
    private func refreshChips() {
        for chip in chips {
            let held = modifiers.contains(chip.modifier)
            let ink: NSColor = held ? .alternateSelectedControlTextColor : .secondaryLabelColor
            chip.button.state = held ? .on : .off
            chip.button.attributedTitle = NSAttributedString(
                string: Keycap.glyph(for: chip.modifier),
                attributes: [.foregroundColor: ink,
                             .font: NSFont.systemFont(ofSize: 12,
                                                      weight: held ? .semibold : .regular)])
        }
    }

    func markConflict(_ marked: Bool) {
        layer?.borderColor = marked ? NSColor.systemRed.cgColor : SettingsStyle.slabEdge
        layer?.borderWidth = marked ? 2 : 1
    }

    // Recording

    static let listeningPrompt = "Press a combination — or build one from the chips."

    func record() {
        guard Self.listening !== self else { return }
        Self.listening?.stopRecording()
        Self.listening = self

        refreshDot(listening: true)
        pulse(true)
        onListening?(true, Self.listeningPrompt)

        recorder.start { [weak self] reading in self?.took(reading) }
    }

    var isListening: Bool { recorder.isListening }

    func stopListening() { stopRecording() }

    private func stopRecording() {
        guard recorder.isListening else { return }
        recorder.stop()
        if Self.listening === self { Self.listening = nil }
        refreshDot(listening: false)
        pulse(false)
        onListening?(false, "")
    }

    private func handTookOver() { stopRecording() }

    /// A refusal is said under the row, and the bubble goes on listening.
    private func took(_ reading: ChordRecorder.Reading) {
        guard case .chord(let chord) = reading else {
            onListening?(true, reading.refusal ?? Self.listeningPrompt)
            return
        }
        stopRecording()
        show(chord)
        onChord?(chord)
    }

    private func refreshDot(listening: Bool) {
        dot.image = NSImage(systemSymbolName: listening ? "record.circle.fill" : "record.circle",
                            accessibilityDescription: "Record a combination")
        dot.contentTintColor = listening ? .controlAccentColor : .secondaryLabelColor
        dot.toolTip = listening ? "Stop recording" : "Record a combination"
    }

    private func pulse(_ on: Bool) {
        guard on else {
            layer?.removeAnimation(forKey: "recording")
            markConflict(false)
            return
        }
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = 2
        let breath = CABasicAnimation(keyPath: "borderColor")
        breath.fromValue = NSColor.controlAccentColor.cgColor
        breath.toValue = NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
        breath.duration = 0.7
        breath.autoreverses = true
        breath.repeatCount = .infinity
        layer?.add(breath, forKey: "recording")
    }

    // Editing by hand

    @objc private func chipFlipped(_ sender: NSButton) {
        handTookOver()
        guard let chip = chips.first(where: { $0.button === sender }) else { return }
        if sender.state == .on { modifiers.insert(chip.modifier) } else { modifiers.remove(chip.modifier) }
        refreshChips()
        compose()
    }

    @objc private func keyPicked() {
        let index = keyPopUp.indexOfSelectedItem
        guard offered.indices.contains(index), let picked = offered[index] else { return }
        key = picked
        compose()
    }

    private func compose() {
        guard let key else { return }
        // fn can't qualify a function-class key, so the chip is dropped rather than composing a chord
        // the file refuses.
        var modifiers = self.modifiers
        if key.isFunctionClass, modifiers.contains(.function) {
            modifiers.remove(.function)
            self.modifiers = modifiers
            refreshChips()
        }
        onChord?(KeyChord(modifiers, key))
    }

    @objc private func dotPressed() {
        if recorder.isListening { stopRecording() } else { record() }
    }
}

// The command half

@MainActor
final class CommandBubble: NSView {

    var onSpelling: (@MainActor (String) -> Void)?

    private(set) var summary = ""

    private let verbPopUp = NSPopUpButton()
    private let well = NSView()
    private var verb: Verb?
    private var argument: (any ArgumentControl)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = SettingsStyle.slabEdge
        translatesAutoresizingMaskIntoConstraints = false

        verbPopUp.addItem(withTitle: "Command…")
        for verb in Vocabulary.verbs { verbPopUp.addItem(withTitle: verb.name) }
        verbPopUp.controlSize = .small
        verbPopUp.translatesAutoresizingMaskIntoConstraints = false
        well.translatesAutoresizingMaskIntoConstraints = false

        addSubview(verbPopUp)
        addSubview(well)
        NSLayoutConstraint.activate([
            verbPopUp.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            verbPopUp.centerYAnchor.constraint(equalTo: centerYAnchor),
            verbPopUp.widthAnchor.constraint(equalToConstant: 152),

            well.leadingAnchor.constraint(equalTo: verbPopUp.trailingAnchor, constant: 6),
            well.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            well.topAnchor.constraint(equalTo: topAnchor),
            well.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        verbPopUp.target = self
        verbPopUp.action = #selector(verbPicked)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    convenience init() { self.init(frame: .zero) }

    func show(_ spelling: String?) {
        let words = (spelling ?? "").split(separator: " ", maxSplits: 1,
                                           omittingEmptySubsequences: false)
        let name = words.first.map(String.init) ?? ""
        let rest = words.count > 1 ? String(words[1]) : ""

        let found = Vocabulary.verb(named: name)
        if found?.name != verb?.name {
            verb = found
            verbPopUp.selectItem(withTitle: found?.name ?? "Command…")
            rebuildArgument()
        }
        summary = found?.summary ?? ""
        argument?.show(rest)
    }

    /// The well's width comes from the row, so the control is told it may compress, here rather than in
    /// each control's init.
    private func rebuildArgument() {
        for view in well.subviews { view.removeFromSuperview() }
        guard let verb else { return argument = nil }

        let control = Self.control(for: verb.argument) { [weak self] in self?.compose() }
        argument = control
        let view = control.view
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        well.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: well.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: well.trailingAnchor),
            view.centerYAnchor.constraint(equalTo: well.centerYAnchor),
        ])
    }

    /// **The one `switch` over `Verb.Argument`.** A new shape is a compile error here and nowhere else.
    private static func control(for argument: Verb.Argument,
                                onChange: @escaping @MainActor () -> Void) -> any ArgumentControl {
        switch argument {
        case .none:
            return NothingControl()
        case .words(let words, let fallback):
            return WordsControl(words: words, fallback: fallback, onChange: onChange)
        case .address(let words, let name, _):
            return AddressControl(words: words, name: name, onChange: onChange)
        case .magnitude(let units):
            return MagnitudeControl(units: units, onChange: onChange)
        // A name is a field too: the verb's parser refuses a second word in the draft's own words.
        case .line(_, let placeholder, let hint), .name(_, let placeholder, let hint):
            return LineControl(placeholder: placeholder, hint: hint, onChange: onChange)
        }
    }

    var written: String? {
        guard let verb, let argument = argument?.written else { return nil }
        return argument.isEmpty ? verb.name : "\(verb.name) \(argument)"
    }

    private func compose() {
        guard let written else { return }
        onSpelling?(written)
    }

    @objc private func verbPicked() {
        verb = Vocabulary.verb(named: verbPopUp.titleOfSelectedItem ?? "")
        summary = verb?.summary ?? ""
        rebuildArgument()
        compose()
    }
}

// The five argument controls

@MainActor
protocol ArgumentControl: AnyObject {
    var view: NSView { get }
    /// `nil` while incomplete, so a half-typed argument isn't refused at every keystroke.
    var written: String? { get }
    func show(_ text: String)
}

/// `written` is `""`, not `nil`, so a verb with no argument is a whole command. Zero height, since a view
/// with no size of its own leaves the well's geometry open.
@MainActor
final class NothingControl: ArgumentControl {
    let view = NSView()
    var written: String? { "" }
    func show(_ text: String) {}

    init() {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 0).isActive = true
    }
}

@MainActor
final class WordsControl: ArgumentControl {
    var view: NSView { popUp }
    private let popUp = NSPopUpButton()
    private let words: [String]
    /// What an omitted argument means, from the vocabulary — `nil` for a verb that requires one.
    private let fallback: String?
    private let onChange: @MainActor () -> Void

    init(words: [String], fallback: String?, onChange: @escaping @MainActor () -> Void) {
        self.words = words
        self.fallback = fallback
        self.onChange = onChange
        popUp.addItems(withTitles: words)
        popUp.controlSize = .small
        popUp.translatesAutoresizingMaskIntoConstraints = false
        popUp.target = self
        popUp.action = #selector(picked)
    }

    var written: String? {
        words.indices.contains(popUp.indexOfSelectedItem) ? words[popUp.indexOfSelectedItem] : nil
    }

    /// An omitted argument shows as its fallback: a bare `fullscreen` is `toggle`, not the first rung.
    func show(_ text: String) {
        guard let index = words.firstIndex(of: text.isEmpty ? (fallback ?? text) : text) else { return }
        popUp.selectItem(at: index)
    }

    @objc private func picked() { onChange() }
}

/// A popup of the relative motions, plus one rung that reveals a field.
@MainActor
final class AddressControl: ArgumentControl {
    var view: NSView { stack }

    static let specific = "specific…"

    private let stack = NSStackView()
    private let popUp = NSPopUpButton()
    private let field = NSTextField()
    private let words: [String]
    private let onChange: @MainActor () -> Void

    init(words: [String], name: Verb.Argument.Name, onChange: @escaping @MainActor () -> Void) {
        self.words = words
        self.onChange = onChange

        popUp.addItems(withTitles: words + [Self.specific])
        popUp.controlSize = .small
        popUp.translatesAutoresizingMaskIntoConstraints = false

        field.controlSize = .small
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.alignment = .center
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 44).isActive = true
        switch name {
        case .alphabet(let addresses):
            field.placeholderString = "\(addresses.first ?? "1")–\(addresses.last ?? "z")"
            field.toolTip = "One of \(addresses.count) addresses: \(addresses.joined())"
        case .number(let floor):
            field.placeholderString = "≥ \(floor)"
            field.toolTip = "A display's place in the enumeration, counting from \(floor)."
        }

        stack.setViews([popUp, field], in: .leading)
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        // The popup gives way, since it sizes itself to its widest item; truncating the short field
        // would hide the whole answer.
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        popUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        popUp.target = self
        popUp.action = #selector(picked)
        field.target = self
        field.action = #selector(typed)
        field.isHidden = true
    }

    var written: String? {
        guard popUp.titleOfSelectedItem == Self.specific else { return popUp.titleOfSelectedItem }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    func show(_ text: String) {
        if let index = words.firstIndex(of: text) {
            popUp.selectItem(at: index)
            field.isHidden = true
            return
        }
        popUp.selectItem(withTitle: Self.specific)
        field.isHidden = false
        // Never over the hand — `show` runs after every edit anywhere in the panel.
        guard field.currentEditor() == nil else { return }
        field.stringValue = text
    }

    @objc private func picked() {
        field.isHidden = popUp.titleOfSelectedItem != Self.specific
        if !field.isHidden { field.window?.makeFirstResponder(field) }
        onChange()
    }

    @objc private func typed() { onChange() }
}

@MainActor
final class MagnitudeControl: ArgumentControl {
    var view: NSView { stack }

    private let stack = NSStackView()
    private let field = NSTextField()
    private let units: NSSegmentedControl
    private let spellings: [String]
    private let onChange: @MainActor () -> Void

    init(units spellings: [String], onChange: @escaping @MainActor () -> Void) {
        self.spellings = spellings
        self.onChange = onChange
        units = NSSegmentedControl(labels: spellings, trackingMode: .selectOne,
                                   target: nil, action: nil)
        units.selectedSegment = 0
        units.controlSize = .small
        units.translatesAutoresizingMaskIntoConstraints = false

        field.controlSize = .small
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 52).isActive = true

        stack.setViews([field, units], in: .leading)
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        field.target = self
        field.action = #selector(typed)
        units.target = self
        units.action = #selector(typed)
    }

    var written: String? {
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, spellings.indices.contains(units.selectedSegment) else { return nil }
        return text + spellings[units.selectedSegment]
    }

    /// The file spells two units four ways (`100px`, `10%`, `100pt`, `100`). An unrecognised suffix
    /// stays in the field rather than being emptied.
    func show(_ text: String) {
        var digits = Substring(text.trimmingCharacters(in: .whitespaces))
        var unit = spellings.first ?? ""
        for spelling in spellings where digits.hasSuffix(spelling) {
            digits = digits.dropLast(spelling.count)
            unit = spelling
            break
        }
        // `pt` is an accepted spelling of points rather than a unit in its own right.
        if digits.hasSuffix("pt") { digits = digits.dropLast(2) }
        if let index = spellings.firstIndex(of: unit) { units.selectedSegment = index }
        guard field.currentEditor() == nil else { return }
        field.stringValue = String(digits)
    }

    @objc private func typed() { onChange() }
}

@MainActor
final class LineControl: ArgumentControl {
    var view: NSView { field }

    private let field = NSTextField()
    private let onChange: @MainActor () -> Void

    init(placeholder: String, hint: String, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        field.controlSize = .small
        field.placeholderString = placeholder
        field.toolTip = hint
        field.translatesAutoresizingMaskIntoConstraints = false
        field.target = self
        field.action = #selector(typed)
    }

    var written: String? {
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    func show(_ text: String) {
        guard field.currentEditor() == nil else { return }
        field.stringValue = text
    }

    @objc private func typed() { onChange() }
}

/// `NSPopUpButton`'s action fires on selection, after its menu has taken the keyboard; this reports the
/// press before.
@MainActor
final class PressReportingPopUpButton: NSPopUpButton {
    var onPress: (@MainActor () -> Void)?

    override func mouseDown(with event: NSEvent) {
        onPress?()
        super.mouseDown(with: event)
    }
}
