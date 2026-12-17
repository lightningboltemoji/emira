import EmiraCore

/// The badge at the low centre of the mock: what the user did, and whether it was honoured.
public struct Cue: Sendable, Equatable {

    public enum Glyph: Sendable, Equatable {
        /// Spelled as a `[keys]` binding spells it, such as `focus right`; `CueTests` parses every one.
        case command(String)
        /// A chord, such as `⌘⇥`, for a cause emira didn't act on and so has no command to name.
        case keys(String)
        /// Which way the fingers went. The arrow never flips with the scroll direction: the strip does.
        case swipe(Direction)
    }

    public enum Direction: Sendable, Equatable { case left, right }

    public enum Answer: Sendable, Equatable {
        case taken
        case declined
    }

    public var glyph: Glyph
    public var answer: Answer

    public init(_ glyph: Glyph, answer: Answer = .taken) {
        self.glyph = glyph
        self.answer = answer
    }

    /// What a beat scripts; the model decides whether it lands.
    public static func command(_ spelling: String) -> Cue { Cue(.command(spelling)) }
    public static func keys(_ spelling: String) -> Cue { Cue(.keys(spelling)) }
    public static func swipe(_ direction: Direction) -> Cue { Cue(.swipe(direction)) }
}

public struct MockFloat: Sendable, Equatable {
    public let window: MockWindow
    /// Fractions of the working area, so it lands in the same place on any display.
    public let at: Rect
    /// Stands in a drawer instead, held clear of the working area's edges as the draft says.
    public let padding: DrawerPadding?

    public init(window: MockWindow, at: Rect) {
        self.window = window
        self.at = at
        self.padding = nil
    }

    public init(window: MockWindow, inDrawer padding: DrawerPadding) {
        self.window = window
        self.at = .zero
        self.padding = padding
    }

    public func frame(in workingArea: Rect) -> Rect {
        if let padding { return workingArea.inset(by: padding.insets(within: workingArea)) }
        return Rect(x: workingArea.minX + workingArea.width * at.minX,
             y: workingArea.minY + workingArea.height * at.minY,
             width: workingArea.width * at.width,
             height: workingArea.height * at.height)
    }
}
