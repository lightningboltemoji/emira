import Testing
import AppKit
import EmiraCore
@testable import EmiraSettings

@MainActor @Suite struct MockContentTests {

    static let projection = Projection(displayFrame: Rect(x: 0, y: 0, width: 1800, height: 1169),
                                       workingArea: Rect(x: 0, y: 39, width: 1800, height: 1130),
                                       k: 0.5)

    @Test func aStillIsRasterizedAtTheSizeItWillBeDrawnAt() throws {
        let image = try #require(MockContent.still(role: .editor,
                                                   size: Size(width: 600, height: 400),
                                                   projection: Self.projection, scale: 2))
        // 600 true points · k 0.5 · 2× backing = 600 device pixels.
        #expect(image.width == 600)
        #expect(image.height == 400)
    }

    /// Cached by pixel size, so windows walking a ladder cost a picture per rung, not one per frame.
    @Test func theSamePictureIsDrawnOnce() throws {
        let size = Size(width: 512, height: 333)
        let first = try #require(MockContent.still(role: .browser, size: size,
                                                   projection: Self.projection, scale: 2))
        let again = try #require(MockContent.still(role: .browser, size: size,
                                                   projection: Self.projection, scale: 2))
        #expect(first === again)
    }

    @Test func aWindowTooSmallToDrawAnswersNothing() {
        #expect(MockContent.still(role: .terminal, size: .zero,
                                  projection: Self.projection, scale: 2) == nil)
    }

    @Test func everyRoleDrawsSomething() throws {
        // A role added without a recipe would be a blank pane rather than a compile error.
        for role in MockRole.allCases {
            let image = try #require(MockContent.still(role: role,
                                                       size: Size(width: 700, height: 500),
                                                       projection: Self.projection, scale: 1))
            #expect(image.width == 350 && image.height == 250)
        }
    }
}
