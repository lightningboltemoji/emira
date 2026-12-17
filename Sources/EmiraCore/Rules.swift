import Foundation

public struct WindowArrival: Sendable, Equatable {

    /// The window an arrival opened out of: the last focused one still on screen, float or not.
    public struct Anchor: Sendable, Equatable {
        public var bundleId: String
        public var frame: Rect

        public init(bundleId: String, frame: Rect) {
            self.bundleId = bundleId
            self.frame = frame
        }
    }

    public var bundleId: String
    public var title: String
    public var role: WindowRole
    public var frame: Rect
    /// `nil` for the first window on a workspace, a window adopted at launch, or one whose anchor has
    /// since gone; the relational matchers then fail rather than guess.
    public var anchor: Anchor?

    public init(bundleId: String, title: String, role: WindowRole = .standard, frame: Rect = .zero,
                from anchor: Anchor? = nil) {
        self.bundleId = bundleId
        self.title = title
        self.role = role
        self.frame = frame
        self.anchor = anchor
    }

    public init(_ snapshot: WindowSnapshot, from anchor: Anchor?) {
        self.init(bundleId: snapshot.bundleId, title: snapshot.title, role: snapshot.role,
                  frame: snapshot.frame, from: anchor)
    }
}

/// Every matcher that is set must match. One with no matcher, or no action, is refused at parse time.
public struct WindowRule: Sendable, Equatable, Codable {

    public var appId: String?
    /// Unanchored, so `'apple'` is a substring test.
    public var appIdRegex: String?
    /// Exact, as every metadata matcher is; `titleRegex` spells a substring test. Read at first sight,
    /// so an app that titles a window a moment later (Electron's often do) shows `""` or its own name.
    public var title: String?
    public var titleRegex: String?
    public var role: WindowRole?

    /// Both dimensions, not area: a window short but full-width is a shape the strip can already hold.
    public var smallerThanFocused: Double?
    public var fromFocusedApp: Bool?

    public var workspace: WorkspaceName?
    /// Overrides the role either way: `false` tiles a window macOS classed a dialog.
    public var float: Bool?
    public var width: PresetSize?
    /// Only into an empty drawer; an occupied one leaves the window to the rule's other fields.
    public var drawer: String?

    public init(appId: String? = nil, appIdRegex: String? = nil,
                title: String? = nil, titleRegex: String? = nil, role: WindowRole? = nil,
                smallerThanFocused: Double? = nil, fromFocusedApp: Bool? = nil,
                workspace: WorkspaceName? = nil, float: Bool? = nil, width: PresetSize? = nil,
                drawer: String? = nil) {
        self.appId = appId
        self.appIdRegex = appIdRegex
        self.title = title
        self.titleRegex = titleRegex
        self.role = role
        self.smallerThanFocused = smallerThanFocused
        self.fromFocusedApp = fromFocusedApp
        self.workspace = workspace
        self.float = float
        self.width = width
        self.drawer = drawer
    }

    public var hasMatcher: Bool {
        appId != nil || appIdRegex != nil || title != nil || titleRegex != nil || role != nil
            || smallerThanFocused != nil || fromFocusedApp != nil
    }

    public var hasAction: Bool { workspace != nil || float != nil || width != nil || drawer != nil }

    /// A float is on no strip, so this is refused at parse time. Only within one rule: two that combine
    /// into it are a merge, not a mistake.
    public var contradictsItself: Bool { float == true && (workspace != nil || width != nil) }

    /// A drawer is on no strip either, and its size is its drawer's. `float` stays legal beside it: it
    /// decides what the window is when the drawer is already full.
    public var drawerContradictsItself: Bool { drawer != nil && (workspace != nil || width != nil) }

    public func matches(_ arrival: WindowArrival) -> Bool {
        if let appId, appId != arrival.bundleId { return false }
        if let title, title != arrival.title { return false }
        if let appIdRegex, !Self.matches(pattern: appIdRegex, arrival.bundleId) { return false }
        if let titleRegex, !Self.matches(pattern: titleRegex, arrival.title) { return false }
        if let role, role != arrival.role { return false }
        if let fromFocusedApp {
            guard let anchor = arrival.anchor,
                  (anchor.bundleId == arrival.bundleId) == fromFocusedApp else { return false }
        }
        if let smallerThanFocused {
            guard let anchor = arrival.anchor,
                  arrival.frame.width < anchor.frame.width * smallerThanFocused,
                  arrival.frame.height < anchor.frame.height * smallerThanFocused else { return false }
        }
        return hasMatcher
    }

    /// A pattern that won't compile matches nothing: the reader refuses one, so only a `Config` built
    /// in code gets here, and matching everything would be the worse mistake.
    static func matches(pattern: String, _ text: String) -> Bool {
        guard let regex = try? Regex(pattern) else { return false }
        return text.contains(regex)
    }
}

public struct RuleOutcome: Sendable, Equatable {
    /// `nil` is the focused one.
    public var workspace: WorkspaceName?
    /// `nil` lets the role decide.
    public var float: Bool?
    /// `nil` is the ladder's first rung.
    public var width: PresetSize?
    public var drawer: String?

    public init(workspace: WorkspaceName? = nil, float: Bool? = nil, width: PresetSize? = nil,
                drawer: String? = nil) {
        self.workspace = workspace
        self.float = float
        self.width = width
        self.drawer = drawer
    }
}

public enum WindowRules {

    public static func outcome(for arrival: WindowArrival, in rules: [WindowRule]) -> RuleOutcome {
        var outcome = RuleOutcome()
        for rule in rules where rule.matches(arrival) {
            if let workspace = rule.workspace { outcome.workspace = workspace }
            if let float = rule.float { outcome.float = float }
            if let width = rule.width { outcome.width = width }
            if let drawer = rule.drawer { outcome.drawer = drawer }
        }
        return outcome
    }
}
