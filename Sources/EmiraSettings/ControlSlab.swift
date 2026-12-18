import AppKit
import EmiraConfig
import EmiraCore

// `.withinWindow` rather than `.behindWindow`: the slab blurs the already-blurred desktop and the dim, a
// second step of depth, where a second `.behindWindow` view would sample what the backdrop does and read
// as flat.

@MainActor
final class ControlSlab: NSVisualEffectView {

    var onChange: (@MainActor (Draft.Edit) -> Void)?
    var onDragChanged: (@MainActor (Bool) -> Void)?
    var onSection: (@MainActor (Setting.Section) -> Void)?
    /// Sent on entering a row; the window decides whether it has dwelt long enough.
    var onHover: (@MainActor (String) -> Void)?
    var onSave: (@MainActor () -> Void)?
    var onDiscard: (@MainActor () -> Void)?
    /// The banner's two answers, when the file has changed underneath an edited draft.
    var onReload: (@MainActor () -> Void)?
    var onKeepEditing: (@MainActor () -> Void)?

    static let width: CGFloat = 720

    // The panel's height is derived, to end half a row into the list. The half is taken off rather than
    // added on: the mock, the gap and the slab are one stack, already about as tall as a scaled display.

    static let rowSpacing: CGFloat = 6
    static let rowPitch: CGFloat = ControlRow.height + rowSpacing
    /// The half is the point: a whole number of rows reads as the end of the list.
    static let visibleRows: CGFloat = 4.5
    static let viewport: CGFloat = rowPitch * visibleRows
    /// The tabs, the collapsed banner, the buttons and the insets between them. Measured, since AppKit
    /// owns a button's height, and `ScrollFadeTests` measures it again.
    static let chrome: CGFloat = 122
    static let height: CGFloat = chrome + viewport

    private let tabs = NSSegmentedControl()
    private let subtabs = NSSegmentedControl()
    private let subtabRow = NSView()
    private let scroll = NSScrollView()
    private let rows = NSStackView()
    private let disclosure = NSButton()
    private let advanced = NSStackView()

    private let refusal = NSTextField(labelWithString: "")
    private let banner = NSView()
    private let bannerText = NSTextField(labelWithString: "")
    private let save = NSButton()
    private let discard = NSButton()

    static let sections: [Setting.Section] = Setting.Section.allCases.filter { section in
        ConfigSchema.settings.contains { $0.section == section }
            || ConfigSchema.bespoke.contains {
                $0.section == section && BespokeEditors.isEditable($0)
            }
    }

    /// Empty for a one-table section, and for one with rows of its own, which a sub-tab would have to
    /// claim for one of its tables. Advanced dials don't count: they sit behind the disclosure, under
    /// headings.
    static func tables(of section: Setting.Section) -> [String] {
        var tables: [String] = []
        for setting in ConfigSchema.settings
        where setting.section == section && !setting.isAdvanced && !tables.contains(setting.table) {
            tables.append(setting.table)
        }
        return tables.count > 1 && !tables.contains(section.rawValue) ? tables : []
    }

    /// The table's path below the section, so `animation.window.pinch` heads "Window pinch", and
    /// `trackpad.glide`, under no section of its name, "Trackpad glide".
    static func title(of table: String, in section: Setting.Section) -> String {
        let prefix = section.rawValue + "."
        let path = table.hasPrefix(prefix) ? String(table.dropFirst(prefix.count)) : table
        let words = path.split(separator: ".").joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private var section: Setting.Section
    /// Which of `tables(of:)` is on screen, or `nil` where the section is one table.
    private var table: String?
    /// In stacking order, and readable so a test can see what the panel built.
    private(set) var controls: [any PanelRow] = []
    private(set) var groups: [String] = []
    private(set) var headings: [String: NSView] = [:]
    private(set) var subtabTitles: [String] = []
    /// Every row and heading, with whether the draft gives it meaning. Shown and hidden rather than
    /// rebuilt, since the row that decides (a style picker) is itself among them.
    private var presence: [(view: NSView, isShown: (Config) -> Bool)] = []
    private var showsAdvanced = false
    /// Held only to show it to the new controls a section switch builds.
    private var shown: Draft?

    init() {
        section = Self.sections.first ?? .layout
        table = Self.tables(of: section).first
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
        material = SettingsStyle.backdropMaterial
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = SettingsStyle.slabRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = SettingsStyle.slabEdge
        build()
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    // Belt and braces: the selector form holds a zeroing weak reference.
    deinit { NotificationCenter.default.removeObserver(self) }

    private func build() {
        let inset = SettingsStyle.slabInset

        tabs.segmentCount = Self.sections.count
        for (i, section) in Self.sections.enumerated() {
            tabs.setLabel(section.title, forSegment: i)
        }
        tabs.trackingMode = .selectOne
        tabs.segmentDistribution = .fillEqually
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(tabPicked)
        tabs.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tabs)

        buildSubtabs()

        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = Self.rowSpacing
        rows.translatesAutoresizingMaskIntoConstraints = false

        // Flipped, or a short section's rows sit at the bottom of the scroller.
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(rows)
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        // The scroller carries the fade, so what dissolves is the rows and not the slab under them.
        scroll.wantsLayer = true
        // How far it is scrolled…
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        // …and how much there is to scroll, which lands a layout pass after the rows do.
        document.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.frameDidChangeNotification,
                                               object: document)

        refusal.font = .systemFont(ofSize: 11)
        refusal.textColor = .systemRed
        refusal.lineBreakMode = .byTruncatingTail
        refusal.translatesAutoresizingMaskIntoConstraints = false
        addSubview(refusal)

        buildBanner()

        save.title = "Save"
        save.bezelStyle = .rounded
        save.keyEquivalent = "\r"
        save.target = self
        save.action = #selector(savePressed)
        save.translatesAutoresizingMaskIntoConstraints = false
        addSubview(save)

        discard.title = "Discard"
        discard.bezelStyle = .rounded
        discard.target = self
        discard.action = #selector(discardPressed)
        discard.translatesAutoresizingMaskIntoConstraints = false
        addSubview(discard)

        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: topAnchor, constant: inset - 4),
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            tabs.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),

            subtabRow.topAnchor.constraint(equalTo: tabs.bottomAnchor),
            subtabRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            subtabRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),

            banner.topAnchor.constraint(equalTo: subtabRow.bottomAnchor, constant: 12),
            banner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            banner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),

            scroll.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            scroll.bottomAnchor.constraint(equalTo: save.topAnchor, constant: -12),

            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -16),

            rows.topAnchor.constraint(equalTo: document.topAnchor),
            rows.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            rows.bottomAnchor.constraint(equalTo: document.bottomAnchor),

            refusal.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            refusal.trailingAnchor.constraint(lessThanOrEqualTo: discard.leadingAnchor, constant: -12),
            refusal.centerYAnchor.constraint(equalTo: save.centerYAnchor),

            save.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            save.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset + 4),
            save.widthAnchor.constraint(equalToConstant: 86),
            discard.trailingAnchor.constraint(equalTo: save.leadingAnchor, constant: -10),
            discard.centerYAnchor.constraint(equalTo: save.centerYAnchor),
            discard.widthAnchor.constraint(equalToConstant: 86),
        ])
    }

    /// Collapsed to nothing for a one-table section, so `chrome` stays a number about the tabs and the
    /// buttons.
    private func buildSubtabs() {
        subtabRow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(subtabRow)

        subtabs.trackingMode = .selectOne
        subtabs.segmentDistribution = .fit
        subtabs.controlSize = .small
        subtabs.target = self
        subtabs.action = #selector(subtabPicked)
        subtabs.translatesAutoresizingMaskIntoConstraints = false
        subtabRow.addSubview(subtabs)

        subtabHeight = subtabRow.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            subtabHeight,
            subtabs.centerXAnchor.constraint(equalTo: subtabRow.centerXAnchor),
            subtabs.centerYAnchor.constraint(equalTo: subtabRow.centerYAnchor),
        ])
        subtabRow.isHidden = true
    }

    private var subtabHeight: NSLayoutConstraint!

    /// Taken off the scroller rather than added to the slab, which would move the mock. Exactly one row
    /// pitch, or the fold would cut between two rows and the list would look finished.
    static let subtabRowHeight: CGFloat = rowPitch

    private func buildBanner() {
        banner.wantsLayer = true
        banner.layer?.cornerRadius = 8
        banner.layer?.cornerCurve = .continuous
        banner.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.18).cgColor
        banner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(banner)

        bannerText.stringValue = "The config file changed on disk."
        bannerText.font = .systemFont(ofSize: 11)
        bannerText.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(bannerText)

        let reload = NSButton(title: "Reload", target: self, action: #selector(reloadPressed))
        reload.bezelStyle = .rounded
        reload.controlSize = .small
        reload.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(reload)

        let keep = NSButton(title: "Keep editing", target: self, action: #selector(keepPressed))
        keep.bezelStyle = .rounded
        keep.controlSize = .small
        keep.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(keep)

        bannerHeight = banner.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            bannerHeight,
            bannerText.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 10),
            bannerText.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            keep.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -8),
            keep.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            reload.trailingAnchor.constraint(equalTo: keep.leadingAnchor, constant: -6),
            reload.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
        ])
        banner.isHidden = true
    }

    private var bannerHeight: NSLayoutConstraint!

    private func rebuildRows() {
        for view in rows.arrangedSubviews { view.removeFromSuperview() }
        for view in advanced.arrangedSubviews { view.removeFromSuperview() }
        controls = []
        groups = []
        headings = [:]
        presence = []
        rebuildSubtabs()

        let entries = ConfigSchema.settings.filter {
            $0.section == section && (table == nil || $0.table == table)
        }
        let surfaces = ConfigSchema.bespoke.filter { $0.section == section }
        var group: String?
        for setting in entries where !setting.isAdvanced {
            groupBreak(into: rows, at: setting, among: entries.filter { !$0.isAdvanced }, from: &group)
            add(setting, to: rows)
            for surface in surfaces where surface.after == setting.key { add(surface, to: rows) }
        }
        for surface in surfaces where surface.after == nil { add(surface, to: rows) }

        let dials = entries.filter(\.isAdvanced)
        guard !dials.isEmpty else { return }

        disclosure.setButtonType(.onOff)
        disclosure.bezelStyle = .disclosure
        disclosure.title = ""
        disclosure.target = self
        disclosure.action = #selector(toggleAdvanced)
        disclosure.state = showsAdvanced ? .on : .off

        let caption = NSTextField(labelWithString: "Advanced")
        caption.font = .systemFont(ofSize: 12, weight: .medium)
        caption.textColor = .secondaryLabelColor
        let header = NSStackView(views: [disclosure, caption])
        header.orientation = .horizontal
        header.spacing = 4
        rows.addArrangedSubview(header)

        advanced.orientation = .vertical
        advanced.alignment = .leading
        advanced.spacing = 6
        advanced.isHidden = !showsAdvanced
        rows.addArrangedSubview(advanced)
        advanced.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        group = nil
        for setting in dials {
            groupBreak(into: advanced, at: setting, among: dials, from: &group)
            add(setting, to: advanced)
        }
    }

    private func rebuildSubtabs() {
        let tables = Self.tables(of: section)
        subtabTitles = tables.map { Self.title(of: $0, in: section) }
        subtabRow.isHidden = tables.isEmpty
        subtabHeight.constant = tables.isEmpty ? 0 : Self.subtabRowHeight
        subtabs.segmentCount = subtabTitles.count
        for (i, title) in subtabTitles.enumerated() { subtabs.setLabel(title, forSegment: i) }
        subtabs.selectedSegment = table.flatMap(tables.firstIndex(of:)) ?? -1
    }

    /// A heading where the settings cross into another table, except the one the tab or sub-tab already
    /// names. It's shown while any row of `stack` under it is.
    private func groupBreak(into stack: NSStackView, at setting: Setting, among settings: [Setting],
                            from group: inout String?) {
        let table = setting.table
        guard table != group else { return }
        group = table
        guard table != section.rawValue, table != self.table else { return }
        let title = Self.title(of: table, in: section)
        groups.append(title)
        let caption = NSTextField(labelWithString: title)
        caption.font = .systemFont(ofSize: 12, weight: .medium)
        caption.textColor = .secondaryLabelColor
        stack.addArrangedSubview(caption)
        headings[title] = caption
        let members = settings.filter { $0.table == table }
        presence.append((caption, { config in members.contains { $0.isShown(in: config) } }))
    }

    /// Every path that changes which controls exist comes through here, so none is left blank.
    private func rebuild() {
        rebuildRows()
        if let shown { show(shown) } else { updateFade() }
    }

    private func add(_ setting: Setting, to stack: NSStackView) {
        let control = ControlFactory.control(
            for: setting,
            onChange: { [weak self] edit in self?.onChange?(edit) },
            onDrag: { [weak self] dragging in self?.onDragChanged?(dragging) },
            onHover: { [weak self] key in self?.onHover?(key) })
        add(control, to: stack)
        presence.append((control.view, setting.isShown(in:)))
    }

    private func add(_ surface: Bespoke, to stack: NSStackView) {
        guard let editor = BespokeEditors.editor(
            for: surface,
            onChange: { [weak self] edit in self?.onChange?(edit) },
            onHover: { [weak self] key in self?.onHover?(key) })
        else { return }
        add(editor, to: stack)
    }

    /// Added before it's constrained: pinned to a stack it isn't in yet, it would share no ancestor.
    private func add(_ control: any PanelRow, to stack: NSStackView) {
        controls.append(control)
        stack.addArrangedSubview(control.view)
        control.view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    func show(_ draft: Draft) {
        shown = draft
        for control in controls { control.show(draft) }
        for entry in presence { entry.view.isHidden = !entry.isShown(draft.config) }
        updateFade()
        refusal.stringValue = draft.refusal ?? ""
        save.isEnabled = draft.isDirty
        discard.isEnabled = draft.isDirty
    }

    // The fade
    //
    // A mask on the scroll view rather than the clip view, whose bounds travel. It's recomputed from two
    // inputs: the clip view's bounds, and the document's frame, which settles a layout pass after the
    // rows go in.

    static let fadeLength: CGFloat = 20

    var wantedFade: ScrollFade {
        let clip = scroll.contentView
        return ScrollFade.over(offset: Double(clip.bounds.origin.y),
                               viewport: Double(clip.bounds.height),
                               content: Double(scroll.documentView?.frame.height ?? 0),
                               length: Double(Self.fadeLength))
    }

    /// Writes the layer every time rather than skipping when the numbers match: a remembered value can
    /// say "already correct" of a scroller with no mask at all.
    private func updateFade() {
        let wanted = wantedFade
        guard let mask = self.mask(for: wanted) else { return }
        // No implicit animation, or every scroll tick becomes a quarter-second cross-fade.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = scroll.bounds
        mask.locations = wanted.locations.map(NSNumber.init(value:))
        CATransaction.commit()
    }

    private func mask(for wanted: ScrollFade) -> CAGradientLayer? {
        guard wanted != .none else {
            scroll.layer?.mask = nil
            return nil
        }
        if let existing = scroll.layer?.mask as? CAGradientLayer { return existing }
        let gradient = CAGradientLayer()
        // Runs downward: the scroller's layer is already geometry-flipped, so this one isn't.
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        gradient.colors = [NSColor.clear.cgColor, NSColor.black.cgColor,
                           NSColor.black.cgColor, NSColor.clear.cgColor]
        gradient.locations = wanted.locations.map(NSNumber.init(value:))
        gradient.frame = scroll.bounds
        scroll.layer?.mask = gradient
        return gradient
    }

    @objc private func scrolled() { updateFade() }

    override func layout() {
        super.layout()
        updateFade()
    }

    func showBanner(_ shown: Bool) {
        banner.isHidden = !shown
        bannerHeight.constant = shown ? 30 : 0
    }

    @objc private func tabPicked() {
        select(section: tabs.selectedSegment)
    }

    /// As clicking the tab does, so a test asks for a section the way a hand does.
    func select(section index: Int) {
        guard Self.sections.indices.contains(index) else { return }
        tabs.selectedSegment = index
        section = Self.sections[index]
        showsAdvanced = false
        table = Self.tables(of: section).first
        rebuild()
        onSection?(section)
    }

    @objc private func subtabPicked() {
        select(table: subtabs.selectedSegment)
    }

    /// Puts the section's set back up, as a tab does, or the previous row's take would go on showing a
    /// setting no longer on screen.
    func select(table index: Int) {
        let tables = Self.tables(of: section)
        guard tables.indices.contains(index) else { return }
        table = tables[index]
        rebuild()
        onSection?(section)
    }

    @objc private func toggleAdvanced() {
        showsAdvanced = disclosure.state == .on
        advanced.isHidden = !showsAdvanced
        updateFade()
    }

    @objc private func savePressed() { onSave?() }
    @objc private func discardPressed() { onDiscard?() }
    @objc private func reloadPressed() { onReload?() }
    @objc private func keepPressed() { onKeepEditing?() }
}

/// How much of each end of the scroller is faded out, as a fraction of its height.
struct ScrollFade: Equatable {
    var top: Double
    var bottom: Double

    static let none = ScrollFade(top: 0, bottom: 0)

    /// `length` is in points. The fade tapers over the last `length` points of travel, since one that
    /// vanished on the final pixel would read as a flicker.
    static func over(offset: Double, viewport: Double, content: Double, length: Double) -> ScrollFade {
        // A half point of slack: content that rounds to the viewport's height fits.
        guard viewport > 0, length > 0, content > viewport + 0.5 else { return .none }
        let above = min(max(0, offset), content - viewport)
        let below = max(0, content - viewport - max(0, offset))
        return ScrollFade(top: min(above, length) / viewport,
                          bottom: min(below, length) / viewport)
    }

    /// From the top edge down. AppKit geometry-flips a flipped view's backing layer, and an
    /// `NSScrollView` is flipped when its document view is, so inside the scroller layer-y 0 is the top.
    var locations: [Double] { [0, top, 1 - bottom, 1] }
}

@MainActor
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
