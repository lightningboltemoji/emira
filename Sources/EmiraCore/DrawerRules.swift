import Foundation

// `[drawers]` and the `[[drawer]]` blocks over it, which relate as `[layout]` and `[[display]]` do: a
// block names one drawer and overrides only the keys it writes. Read on every opening, like a display
// rule, which is safe because a margin is no window's fact.

/// Each side in the size grammar: 1 or less is a fraction of that side's axis, anything larger is
/// points.
public struct DrawerPadding: Sendable, Equatable, Codable {
    public var top: PresetSize
    public var left: PresetSize
    public var bottom: PresetSize
    public var right: PresetSize

    public init(top: PresetSize = .proportion(0.1), left: PresetSize = .proportion(0.1),
                bottom: PresetSize = .proportion(0.1), right: PresetSize = .proportion(0.1)) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    /// Fractions of each axis rather than of one, so equal fractions are a shape like the display's.
    public func insets(within area: Rect) -> EdgeInsets {
        func points(_ size: PresetSize, of extent: Double) -> Double {
            switch size {
            case .proportion(let fraction): return extent * fraction
            case .fixed(let points): return points
            }
        }
        return EdgeInsets(top: points(top, of: area.height), left: points(left, of: area.width),
                          bottom: points(bottom, of: area.height), right: points(right, of: area.width))
    }
}

public struct DrawerSettings: Sendable, Equatable, Codable {
    public var padding: DrawerPadding
    /// Above 1 is clamped in the reducer, as `unfocusedOpacity` is.
    public var backdropOpacity: Double

    public init(padding: DrawerPadding = DrawerPadding(), backdropOpacity: Double = 1) {
        self.padding = padding
        self.backdropOpacity = backdropOpacity
    }
}

/// Matched by exact name: drawers are named by the file's author, so there's nothing to pattern.
public struct DrawerRule: Sendable, Equatable, Codable {
    public var name: String
    public var top: PresetSize?
    public var left: PresetSize?
    public var bottom: PresetSize?
    public var right: PresetSize?
    public var backdropOpacity: Double?

    public init(name: String, top: PresetSize? = nil, left: PresetSize? = nil,
                bottom: PresetSize? = nil, right: PresetSize? = nil, backdropOpacity: Double? = nil) {
        self.name = name
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
        self.backdropOpacity = backdropOpacity
    }

    public var hasOverride: Bool {
        top != nil || left != nil || bottom != nil || right != nil || backdropOpacity != nil
    }

    public func apply(to settings: inout DrawerSettings) {
        if let top { settings.padding.top = top }
        if let left { settings.padding.left = left }
        if let bottom { settings.padding.bottom = bottom }
        if let right { settings.padding.right = right }
        if let backdropOpacity { settings.backdropOpacity = backdropOpacity }
    }
}

extension Config {
    /// Every block naming the drawer, in file order, so a later one wins field by field.
    public func drawer(named name: String) -> DrawerSettings {
        drawerRules.reduce(into: drawers) { settings, rule in
            if rule.name == name { rule.apply(to: &settings) }
        }
    }
}
