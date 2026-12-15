import AppKit
import Foundation

// `gate` holds boot in a modal session: before `NSApplication.run()` a modal loop is the one way to
// wait, and it keeps the daemon's boot straight-line.

@MainActor
public final class OnboardingWindow: NSObject, NSWindowDelegate {

    public enum Outcome: Equatable, Sendable {
        /// The window never opened, and boot continues in this process.
        case granted
        /// The window was shown, so emira must be launched again. `missing` is what was still
        /// outstanding when it closed.
        case restart(missing: [String])
    }

    /// `screens.first`, not `NSScreen.main`: the first is the display with the menu bar.
    @discardableResult
    public static func gate(_ model: OnboardingModel,
                            screen: NSScreen? = NSScreen.screens.first) -> Outcome {
        guard !model.isSatisfied else { return .granted }
        // Held in a local for the duration: `NSWindow.delegate` is weak, and so is the heartbeat's
        // capture of it.
        let gate = OnboardingWindow(model: model, screen: screen)
        return gate.run()
    }

    private static let columnWidth: CGFloat = 420

    private static let wordmarkPadding: CGFloat = 24

    private let window: NSWindow
    private let screen: NSScreen?
    private let heartbeat: any Heartbeat = DispatchHeartbeat()
    private let delay: any DelayScheduler = DispatchScheduler()

    private var model: OnboardingModel
    private var hasStopped = false

    /// At most one subprocess probe in flight; the answer is the only thing that starts the next.
    private var isProbing = false

    private var prompted: Set<GrantRow.Service> = []

    private var indicators: [NSTextField] = []
    private var buttons: [NSButton] = []
    private let statusLabel = NSTextField(labelWithString: "")

    private lazy var quitButton = PulseButton(title: "Quit emira", target: self, action: #selector(quit))

    private init(model: OnboardingModel, screen: NSScreen?) {
        self.model = model
        self.screen = screen
        self.window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                               styleMask: [.titled, .closable, .fullSizeContentView],
                               backing: .buffered,
                               defer: false)
        super.init()
        build()
    }

    private func run() -> Outcome {
        render()
        place()

        // On screen *before* the modal session, which is the whole of the placement working:
        // `runModal(for:)` centres a window it has to show itself, silently discarding the frame above.
        window.orderFrontRegardless()

        // The system's prompt waits for the first drain, when ours is already up to explain it.
        delay.schedule(after: 0) { [weak self] in self?.ask() }
        heartbeat.start(every: OnboardingModel.pollInterval) { [weak self] in self?.poll() }
        NSApp.activate()
        NSApp.runModal(for: window)
        heartbeat.stop()
        window.orderOut(nil)
        return .restart(missing: model.missing)
    }

    /// Called again when the quit button appears: `setContentSize` alone grows the window upward, out of
    /// its inset and under the menu bar.
    private func place(animated: Bool = false) {
        window.setContentSize(window.contentView?.fittingSize ?? .zero)
        guard let visible = screen?.visibleFrame else { return window.center() }
        var frame = window.frame
        frame.origin = OnboardingPlacement.origin(for: frame.size, in: visible)
        window.setFrame(frame, display: true, animate: animated)
    }

    /// Only the first outstanding grant: fired together, macOS shows the Accessibility prompt and drops
    /// the other.
    private func ask() {
        guard let row = model.rows.first(where: { !$0.grant.isGranted }),
              prompted.insert(row.service).inserted else { return }
        row.request()
    }

    private func poll() {
        probe()
        update(model.refreshed())
    }

    /// Only once Screen Recording is the row being asked about: until then a probe per tick buys nothing.
    private func probe() {
        guard !isProbing,
              let index = model.rows.firstIndex(where: { !$0.grant.isGranted }),
              model.rows[index].service == .screenRecording else { return }
        isProbing = true
        Permissions.probeScreenRecording { [weak self] grant in
            guard let self else { return }
            isProbing = false
            guard grant.isGranted else { return }
            var next = model
            next.rows[index].grant = .granted
            update(next)
        }
    }

    private func update(_ next: OnboardingModel) {
        guard next != model else { return }
        model = next
        render()
        guard model.isSatisfied else { return ask() }
        heartbeat.stop()
        place(animated: true)
    }

    public func windowWillClose(_ notification: Notification) {
        stop()
    }

    @objc private func quit() {
        stop()
    }

    /// Exactly once: a `stopModal` arriving after the session has ended is remembered, and closes the
    /// next one.
    private func stop() {
        guard !hasStopped else { return }
        hasStopped = true
        NSApp.stopModal()
    }

    private func build() {
        window.title = "emira"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        // Above System Settings, so the row can be watched turning ✅ from the pane.
        window.level = .floating
        window.delegate = self

        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 14
        // The top inset clears the transparent title bar the content extends under.
        content.edgeInsets = NSEdgeInsets(top: 26, left: 24, bottom: 22, right: 24)

        let wordmark = Wordmark()
        content.addArrangedSubview(wordmark)
        content.setCustomSpacing(18 + Self.wordmarkPadding, after: wordmark)
        content.edgeInsets.top += Self.wordmarkPadding

        for paragraph in model.paragraphs {
            content.addArrangedSubview(Self.label(paragraph))
        }

        let grants = table()
        content.addArrangedSubview(grants)
        content.setCustomSpacing(16, after: grants)

        quitButton.keyEquivalent = "\r"
        quitButton.isHidden = true
        content.addArrangedSubview(quitButton)
        content.setCustomSpacing(14, after: quitButton)

        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 0
        statusLabel.preferredMaxLayoutWidth = Self.columnWidth
        Self.constrainToColumn(statusLabel)
        content.addArrangedSubview(statusLabel)

        window.contentView = content
    }

    private func table() -> NSView {
        var cells: [[NSView]] = []
        for (index, row) in model.rows.enumerated() {
            let indicator = NSTextField(labelWithString: row.indicator)
            indicator.font = .systemFont(ofSize: 15)
            indicators.append(indicator)

            let name = NSTextField(labelWithString: row.name)
            name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            let purpose = NSTextField(labelWithString: row.purpose)
            purpose.font = .preferredFont(forTextStyle: .footnote)
            purpose.textColor = .secondaryLabelColor
            let described = NSStackView(views: [name, purpose])
            described.orientation = .vertical
            described.alignment = .leading
            described.spacing = 1

            let button = NSButton(title: "Open Settings", target: self, action: #selector(openSettings))
            button.bezelStyle = .rounded
            button.tag = index
            button.toolTip = "System Settings › \(row.pane)"
            buttons.append(button)

            cells.append([indicator, described, button])
        }

        let grid = NSGridView(views: cells)
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.rowSpacing = 12
        grid.columnSpacing = 12
        grid.rowAlignment = .none
        grid.column(at: 1).xPlacement = .fill
        grid.column(at: 2).xPlacement = .trailing
        for index in 0..<grid.numberOfRows { grid.row(at: index).yPlacement = .center }
        // A fixed indicator column: ✅ and ❌ are not the same width, and the rest of the row must not
        // move when one flips.
        grid.column(at: 0).width = 22

        // A plain container inside the box, pinned: `NSBox` handles the appearance-aware fill and border,
        // explicit constraints handle the size.
        let inner = NSView()
        inner.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 14),
            grid.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -14),
            grid.topAnchor.constraint(equalTo: inner.topAnchor, constant: 12),
            grid.bottomAnchor.constraint(equalTo: inner.bottomAnchor, constant: -12),
        ])

        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.fillColor = .controlBackgroundColor
        box.borderColor = .separatorColor
        box.borderWidth = 1
        box.cornerRadius = 10
        box.contentViewMargins = .zero
        box.contentView = inner
        Self.constrainToColumn(box)
        return box
    }

    private func render() {
        for (index, row) in model.rows.enumerated() {
            indicators[index].stringValue = row.indicator
            // Nothing left to do in a pane whose switch is already on.
            buttons[index].isEnabled = !row.grant.isGranted
        }
        statusLabel.stringValue = model.status
        quitButton.isHidden = !model.isSatisfied
        if model.isSatisfied { window.makeFirstResponder(quitButton) }
    }

    @objc private func openSettings(_ sender: NSButton) {
        guard model.rows.indices.contains(sender.tag),
              let url = URL(string: model.rows[sender.tag].url) else { return }
        NSWorkspace.shared.open(url)
    }

    private static func label(_ markup: String) -> NSTextField {
        let field = NSTextField(labelWithAttributedString: attributed(markup))
        field.isSelectable = true
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        field.preferredMaxLayoutWidth = columnWidth
        constrainToColumn(field)
        return field
    }

    private static func constrainToColumn(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: columnWidth).isActive = true
    }

    /// `NSAttributedString(AttributedString)` carries presentation intents and no `.font`, which an
    /// `NSTextField` draws as plain text, so the fonts are ours.
    private static func attributed(_ markup: String) -> NSAttributedString {
        let body = NSFont.preferredFont(forTextStyle: .body)
        let plain: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: NSColor.labelColor]
        guard let parsed = try? AttributedString(
                markdown: markup,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSAttributedString(string: markup, attributes: plain)
        }

        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var attributes = plain
            if intent.contains(.code) {
                attributes[.font] = NSFont.monospacedSystemFont(ofSize: body.pointSize - 1,
                                                                weight: .regular)
            } else if intent.contains(.stronglyEmphasized) {
                attributes[.font] = NSFont.boldSystemFont(ofSize: body.pointSize)
            }
            result.append(NSAttributedString(string: String(parsed[run.range].characters),
                                             attributes: attributes))
        }
        return result
    }
}
