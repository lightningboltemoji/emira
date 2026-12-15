import EmiraConfig
import EmiraCore
import EmiraGuide

public struct GuideFrame: Sendable, Equatable {

    public let drawing: GuideDrawing
    public let settings: GuideSettings
    /// Apart from the drawing's own, since it travels under a spring when `position` changes.
    public let panel: Rect

    public var style: GuideStyle { drawing.style }

    static func all(showing styles: [GuideStyle], config: Config, scene: Scene, workingArea: Rect,
                    frames: [WindowId: Rect]) -> [GuideFrame] {
        guard !styles.isEmpty else { return [] }
        let input = GuideInput(scene: scene, workingArea: workingArea, frames: frames)
        return styles.compactMap { style in
            GuideDrawing.of(style, input: input, settings: config.guide, face: GuideTypeface.face,
                            name: MockNames.name(for:))
                .map { GuideFrame(drawing: $0, settings: config.guide, panel: $0.panel) }
        }
    }

    public func on(panel moved: Rect) -> GuideFrame {
        GuideFrame(drawing: drawing, settings: settings, panel: moved)
    }
}

extension GuideInput {
    /// A role stands in for the bundle id, which `GuideSources` resolves. Floats take no part, as in
    /// the real guide.
    init(scene: Scene, workingArea: Rect, frames: [WindowId: Rect]) {
        self.init(workingArea: workingArea,
                  columns: scene.columns.map { column in
                      GuideInput.Column(id: column.id,
                                        windows: column.windows.map {
                                            GuideInput.Window(id: $0.id, bundleId: $0.role.rawValue)
                                        })
                  },
                  frames: frames,
                  focus: scene.focus,
                  divides: scene.kind == .strip)
    }
}

/// Fixed, unlike the icons: an icon is recognisable whichever candidate app answered, and a word isn't.
enum MockNames {
    static let names: [MockRole: String] = [
        .editor: "Code", .browser: "Safari", .terminal: "Terminal",
        .chat: "Slack", .notes: "Notes", .music: "Music",
    ]

    static func name(for bundleId: String) -> String {
        MockRole(rawValue: bundleId).flatMap { names[$0] } ?? bundleId
    }
}
