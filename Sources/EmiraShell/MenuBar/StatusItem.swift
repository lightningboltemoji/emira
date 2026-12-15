import AppKit
import ServiceManagement
import EmiraConfig
import EmiraCore
import EmiraSettings

public enum ConfigStatus: Equatable, Sendable {

    /// The file loads — or isn't there, which means the same thing.
    case loaded

    /// A reload failed, and the settings from before it broke are still running.
    case broken(String)

    /// Broken since launch, so the desktop is left alone until it parses.
    case neverLoaded(String)

    public var error: String? {
        switch self {
        case .loaded:                                       return nil
        case .broken(let error), .neverLoaded(let error):   return error
        }
    }
}

public struct StatusModel: Equatable, Sendable {

    /// The acting display's address, which takes the title.
    public var workspace: WorkspaceName

    /// The other displays' addresses, in enumeration order.
    public var elsewhere: [WorkspaceName] = []

    public var configStatus: ConfigStatus

    /// Listed in the menu, not the title: an override is chosen, so it's something to find rather than
    /// an alarm.
    public var overrides: [String] = []

    public init(workspace: WorkspaceName = .first, elsewhere: [WorkspaceName] = [],
                configStatus: ConfigStatus = .loaded, overrides: [String] = []) {
        self.workspace = workspace
        self.elsewhere = elsewhere
        self.configStatus = configStatus
        self.overrides = overrides
    }

    public var title: String { configStatus.error == nil ? workspace.description : "!" }

    public var tooltip: String {
        switch configStatus {
        case .loaded:       return "emira — workspace \(addresses)"
        case .broken:       return "emira — config error (workspace \(addresses))"
        case .neverLoaded:  return "emira — config error (not managing windows)"
        }
    }

    private var addresses: String {
        guard !elsewhere.isEmpty else { return workspace.description }
        return "\(workspace) (also \(elsewhere.map(\.description).joined(separator: ", ")))"
    }

    /// `nil` when nothing is wrong, which also leaves the diagnostic out of the menu.
    public var consequence: String? {
        switch configStatus {
        case .loaded:       return nil
        case .broken:       return "emira is running with the last settings that loaded."
        case .neverLoaded:  return "emira starts managing windows when it parses."
        }
    }

    /// The diagnostic, wrapped so an absolute path can't make the menu wider than the screen.
    public func diagnosticLines(width: Int = 56) -> [String] {
        guard let error = configStatus.error else { return [] }
        return Self.wrap(error, at: width)
    }

    /// A word longer than `width` (a long path) is left whole: a broken path can't be pasted into a
    /// terminal.
    static func wrap(_ text: String, at width: Int) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: true) {
            if line.isEmpty {
                line = String(word)
            } else if line.count + 1 + word.count <= width {
                line += " " + word
            } else {
                lines.append(line)
                line = String(word)
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }
}

public enum LoginItem: Sendable {
    /// Not running from an app bundle — a bare `swift build` binary has nothing to register.
    case unavailable
    case enabled
    case disabled
    /// Registered, but switched off by the user. We can't turn it back on from here; only they can.
    case requiresApproval

    /// `Bundle.main.bundleIdentifier` is `nil` for a bare SwiftPM executable and set for anything with
    /// an `Info.plist` — the distinction `SMAppService` cares about.
    public static var isBundled: Bool { Bundle.main.bundleIdentifier != nil }

    /// Read when the menu opens, never cached: the user can change it in System Settings while we run.
    public static var current: LoginItem {
        guard isBundled else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled:          return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered:    return .disabled
        case .notFound:         return .disabled
        @unknown default:       return .disabled
        }
    }

    public static func set(_ wanted: Bool) throws {
        if wanted {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

@MainActor
public final class MenuBarItem: NSObject, NSMenuDelegate {

    public var onQuit: (@MainActor () -> Void)?

    public var onError: (@MainActor (String) -> Void)?
    public var onResetOverrides: (@MainActor () -> Void)?
    public var onSettingsVisible: (@MainActor (Bool) -> Void)?

    private let item: NSStatusItem
    private var model: StatusModel
    /// The file the daemon actually loaded, which `$EMIRA_CONFIG` may have moved.
    private let configPath: String
    /// Not an owner: the window clears this from its own close, and letting go here would orphan its
    /// scrims rather than take them down.
    private var settings: SettingsWindow?

    public init(model: StatusModel = StatusModel(), configPath: String = Config.defaultPath()) {
        self.item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.model = model
        self.configPath = configPath
        super.init()
        let menu = NSMenu()
        // Diagnostic lines are disabled items with no action; automatic enabling would fight us.
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        render()
    }

    /// One assignment, so a desktop where both changed renders once.
    public func setWorkspaces(_ workspace: WorkspaceName, elsewhere: [WorkspaceName] = []) {
        update {
            $0.workspace = workspace
            $0.elsewhere = elsewhere
        }
    }

    public var workspace: WorkspaceName {
        get { model.workspace }
        set { update { $0.workspace = newValue } }
    }

    public var configStatus: ConfigStatus {
        get { model.configStatus }
        set { update { $0.configStatus = newValue } }
    }

    public var overrides: [String] {
        get { model.overrides }
        set { update { $0.overrides = newValue } }
    }

    private func update(_ change: (inout StatusModel) -> Void) {
        var next = model
        change(&next)
        guard next != model else { return }     // the pump reduces at 120 Hz; a scroll changes nothing here
        model = next
        render()
    }

    private func render() {
        guard let button = item.button else { return }
        button.title = model.title
        button.toolTip = model.tooltip
    }

    /// Rebuilt every time it opens rather than kept in sync: the login-item registration can be
    /// changed in System Settings, and the diagnostic can change while the menu is closed.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let small = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)

        if let consequence = model.consequence {
            menu.addItem(disabled("Config failed to parse"))
            for line in model.diagnosticLines() {
                menu.addItem(disabled(line, font: small))
            }
            menu.addItem(disabled(consequence))
            menu.addItem(.separator())
        }

        if !model.overrides.isEmpty {
            menu.addItem(disabled("Overriding the config file"))
            for line in model.overrides {
                menu.addItem(disabled(line, font: small))
            }
            let reset = NSMenuItem(title: "Reset overrides", action: #selector(resetOverrides),
                                   keyEquivalent: "")
            reset.target = self
            menu.addItem(reset)
            menu.addItem(.separator())
        }

        let login = NSMenuItem(title: "Open at login",
                               action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        switch LoginItem.current {
        case .unavailable:
            login.isEnabled = false
            login.toolTip = "Available when emira runs from its app bundle."
        case .enabled:
            login.state = .on
        case .disabled:
            login.state = .off
        case .requiresApproval:
            // Registered, and the user turned it off. Mixed, because on or off would both be a lie.
            login.state = .mixed
            login.toolTip = "Turned off in System Settings › General › Login Items."
        }
        menu.addItem(login)

        // `⌘,` belongs to the settings window; the file stays one click away, and a config that won't
        // parse is the one most worth opening.
        let config = NSMenuItem(title: "Open config file",
                                action: #selector(openConfigFile), keyEquivalent: "")
        config.target = self
        config.toolTip = configPath
        menu.addItem(config)

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings", action: #selector(openSettings),
                                  keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let quit = NSMenuItem(title: "Quit emira", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func disabled(_ title: String, font: NSFont? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if let font {
            item.attributedTitle = NSAttributedString(string: title, attributes: [.font: font])
        }
        return item
    }

    @objc private func openConfigFile() {
        do {
            try ConfigFile.open(at: configPath)
        } catch {
            onError?("config file: \(error.localizedDescription)")
        }
    }

    @objc private func openSettings() {
        guard settings == nil else { return }
        do {
            try ConfigFile.create(at: configPath)
            settings = try SettingsWindow.open(
                text: currentText(),
                onSave: { [weak self] rendered, basedOn in
                    self?.save(rendered, basedOn: basedOn)
                },
                onClose: { [weak self] in
                    guard let self else { return }
                    settings = nil
                    onSettingsVisible?(false)
                })
            onSettingsVisible?(true)
        } catch {
            onError?("settings: \(error.localizedDescription)")
        }
    }

    private func currentText() -> String {
        (try? String(contentsOfFile: configPath, encoding: .utf8)) ?? ""
    }

    public func configFileChanged() {
        settings?.fileChanged(text: currentText())
    }

    /// Checked against the disk first: an edit landing after the window last looked would slip past
    /// it, and a comment-only edit never changes the `Config` the loader reports.
    private func save(_ rendered: String, basedOn: String) {
        guard currentText() == basedOn else {
            onError?("settings: the config file changed on disk — nothing was written")
            return
        }
        do {
            try Data(rendered.utf8).write(to: URL(fileURLWithPath: configPath), options: .atomic)
            settings?.saved()
        } catch {
            onError?("settings: \(error.localizedDescription)")
        }
    }

    @objc private func toggleLoginItem() {
        let wanted = LoginItem.current != .enabled
        do {
            try LoginItem.set(wanted)
        } catch {
            onError?("login item: \(error.localizedDescription)")
        }
    }

    @objc private func resetOverrides() {
        onResetOverrides?()
    }

    @objc private func quit() {
        onQuit?()
    }
}
