import Foundation

/// `allCases` is the drawing order, in both hosts.
public enum GuideStyle: String, Sendable, Equatable, CaseIterable {
    case preview
    case names
}

public enum GuideDrawing: Equatable, Sendable {
    case preview(GuideLayout)
    case names(NamesModel)

    public var style: GuideStyle {
        switch self {
        case .preview: return .preview
        case .names:   return .names
        }
    }

    /// Where the panel belongs; a host may move it there under a spring.
    public var panel: Rect {
        switch self {
        case .preview(let layout): return layout.panel
        case .names(let model):    return model.panel
        }
    }

    /// `nil` for a guide with nothing to draw: degenerate numbers, or no column to name.
    public static func of(_ style: GuideStyle, input: GuideInput, settings: GuideSettings,
                          face: GuideFace, name: (String) -> String = { $0 }) -> GuideDrawing? {
        switch style {
        case .preview:
            return GuideModel.layout(input, settings: settings.preview).map(GuideDrawing.preview)
        case .names:
            return NamesModel.model(input, settings: settings.names, face: face, name: name)
                .map(GuideDrawing.names)
        }
    }
}
