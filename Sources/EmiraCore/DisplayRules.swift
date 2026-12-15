import Foundation

// A display overrides only what is resolved against its working area: the layout kind is a
// workspace's, and the resize settings are about the hand, not the screen. Unlike a window rule it's
// consulted on every layout, which is safe because a gap is no window's fact.

/// Every matcher that is set must match. One with no matcher, or setting nothing, is refused at parse
/// time.
public struct DisplayRule: Sendable, Equatable, Codable {
    /// Matched exactly: the name `emira watch` prints.
    public var name: String?
    /// Unanchored, as a window rule's patterns are.
    public var nameRegex: String?

    public var columnGap: Double?
    public var windowGap: Double?
    public var outerGaps: EdgeInsetsPatch

    public init(name: String? = nil, nameRegex: String? = nil,
                columnGap: Double? = nil, windowGap: Double? = nil,
                outerGaps: EdgeInsetsPatch = EdgeInsetsPatch()) {
        self.name = name
        self.nameRegex = nameRegex
        self.columnGap = columnGap
        self.windowGap = windowGap
        self.outerGaps = outerGaps
    }

    public var hasMatcher: Bool { name != nil || nameRegex != nil }

    public var hasOverride: Bool { columnGap != nil || windowGap != nil || !outerGaps.isEmpty }

    public func matches(_ display: String) -> Bool {
        if let name, name != display { return false }
        if let nameRegex, !WindowRule.matches(pattern: nameRegex, display) { return false }
        return hasMatcher
    }

    public func apply(to config: inout Config) {
        if let columnGap { config.columnGap = columnGap }
        if let windowGap { config.windowGap = windowGap }
        config.outerGaps = outerGaps.applied(to: config.outerGaps)
    }
}

extension Config {
    /// Every `[[display]]` block naming the display, in file order, so a later one wins field by field.
    public func on(display name: String) -> Config {
        displays.reduce(into: self) { config, rule in
            if rule.matches(name) { rule.apply(to: &config) }
        }
    }
}
