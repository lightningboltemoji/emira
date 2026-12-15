import Foundation
import Testing
@testable import EmiraCore

@Suite struct GuideDrawingTests {

    static let working = Rect(x: 0, y: 0, width: 1000, height: 800)

    static let face = NamesModelTests.face

    static func input(_ windows: [UInt64]) -> GuideInput {
        var frames: [WindowId: Rect] = [:]
        var columns: [GuideInput.Column] = []
        for (index, id) in windows.enumerated() {
            frames[WindowId(id)] = Rect(x: Double(index) * 500, y: 0, width: 480, height: 800)
            columns.append(GuideInput.Column(id: ColumnId(UInt64(index + 1)),
                                             windows: [GuideInput.Window(id: WindowId(id),
                                                                         bundleId: "com.test.app")]))
        }
        return GuideInput(workingArea: working, columns: columns, frames: frames)
    }

    static func settings(preview: Bool = true, names: Bool = true,
                         previewDuration: Double = 1, namesDuration: Double = 2) -> GuideSettings {
        GuideSettings(preview: PreviewGuideSettings(enabled: preview, duration: previewDuration),
                      names: NamesGuideSettings(enabled: names, duration: namesDuration))
    }

    // What is on, and for how long

    @Test func theEnabledGuidesComeBackInDrawingOrder() {
        #expect(Self.settings().enabledStyles == [.preview, .names])
        #expect(Self.settings(preview: false).enabledStyles == [.names])
        #expect(Self.settings(preview: false, names: false).enabledStyles.isEmpty)
        // `allCases`' order, which both hosts build their renderers from.
        #expect(GuideStyle.allCases == [.preview, .names])
    }

    @Test func aStyleResolvesToItsOwnTable() {
        let settings = Self.settings()
        #expect(settings.table(of: .preview).duration == 1)
        #expect(settings.table(of: .names).duration == 2)
        #expect(settings.table(of: .preview).position == settings.preview.position)
        #expect(settings.table(of: .names).position == settings.names.position)
    }

    // One frame of one guide

    @Test func aDrawingCarriesTheStyleAndThePanelTheModelPlaced() throws {
        let settings = Self.settings()
        let preview = try #require(GuideDrawing.of(.preview, input: Self.input([1, 2]),
                                                   settings: settings, face: Self.face))
        let names = try #require(GuideDrawing.of(.names, input: Self.input([1, 2]),
                                                 settings: settings, face: Self.face))
        #expect(preview.style == .preview)
        #expect(names.style == .names)
        #expect(preview.panel == GuideModel.layout(Self.input([1, 2]),
                                                   settings: settings.preview)?.panel)
        #expect(names.panel == NamesModel.model(Self.input([1, 2]), settings: settings.names,
                                                face: Self.face, name: { $0 })?.panel)
    }

    /// The screen you're on is still a screen, but a row of names with no column has nothing to say.
    @Test func anEmptyStripLeavesTheMinimapARibbonAndTheNamesGuideNothing() throws {
        let empty = Self.input([])
        let ribbon = try #require(GuideDrawing.of(.preview, input: empty, settings: Self.settings(),
                                                  face: Self.face))
        #expect(ribbon == .preview(try #require(GuideModel.layout(empty,
                                                                  settings: Self.settings().preview))))
        #expect(!ribbon.panel.isEmpty)

        #expect(GuideDrawing.of(.names, input: empty, settings: Self.settings(),
                                face: Self.face) == nil)
    }

    @Test func aDisplayWithNoWorkingAreaDrawsNeither() {
        let nothing = GuideInput(workingArea: .zero, columns: [], frames: [:])
        for style in GuideStyle.allCases {
            #expect(GuideDrawing.of(style, input: nothing, settings: Self.settings(),
                                    face: Self.face) == nil)
        }
    }

    @Test(arguments: [1, 3, 12, 60, 200])
    func neitherGuideOutgrowsTheWorkingArea(_ columns: Int) throws {
        let input = Self.input((1...UInt64(columns)).map { $0 })
        for style in GuideStyle.allCases {
            let panel = try #require(GuideDrawing.of(style, input: input, settings: Self.settings(),
                                                     face: Self.face,
                                                     name: { _ in "activity monitor" })).panel
            #expect(panel.minX >= Self.working.minX && panel.maxX <= Self.working.maxX,
                    "\(style) at \(columns) columns runs off the display: \(panel)")
            #expect(panel.minY >= Self.working.minY && panel.maxY <= Self.working.maxY,
                    "\(style) at \(columns) columns runs off the display: \(panel)")
        }
    }

    @Test func onlyTheNamesGuideAsksWhatAnAppIsCalled() throws {
        var asked: [String] = []
        _ = GuideDrawing.of(.preview, input: Self.input([1]), settings: Self.settings(),
                            face: Self.face, name: { asked.append($0); return $0 })
        #expect(asked.isEmpty)

        _ = GuideDrawing.of(.names, input: Self.input([1]), settings: Self.settings(),
                            face: Self.face, name: { asked.append($0); return "Editor" })
        #expect(asked == ["com.test.app"])
    }
}
