import Testing
import EmiraConfig
import EmiraCore
@testable import EmiraSettings

// `layout.center-focused-column` needs a set that doesn't fit on one screen: where everything is
// already visible, centring and the minimal reveal are the same arrangement.

@Suite struct LongStripTests {

    static let area = PreviewModelTests.workingArea

    static func config(center: Bool) -> Config {
        var config = Config()
        config.centerFocusedColumn = center
        return config
    }

    static func state(_ center: Bool, at t: Double) throws -> PreviewState {
        let config = Self.config(center: center)
        let take = try #require(Catalog.take(for: "layout.center-focused-column", config: config))
        return PreviewModel.state(of: take, at: t, config: config, workingArea: area)
    }

    @Test func theSetIsLongerThanTheScreen() throws {
        let state = try Self.state(false, at: 0)
        let strip = state.frames.values.reduce(Rect?.none) { union, frame in
            union.map { $0.union(frame) } ?? frame
        }
        let extent = try #require(strip)
        #expect(extent.width > Self.area.width * 2.5)
    }

    @Test func theTwoRungsRestInDifferentPlaces() throws {
        // Sampled after the second reveal has settled, which is where the hold is.
        let off = try Self.state(false, at: 2.9)
        let on = try Self.state(true, at: 2.9)
        #expect(off.scrollOffset != on.scrollOffset)
    }

    @Test func offStopsTheRevealedColumnFlushAgainstTheEdge() throws {
        let off = try Self.state(false, at: 2.9)
        let focused = try #require(off.focusFrame)
        #expect(abs(focused.maxX - (Self.area.maxX)) < 1.0)
    }

    @Test func onCarriesItOnToTheMiddle() throws {
        let on = try Self.state(true, at: 2.9)
        let focused = try #require(on.focusFrame)
        #expect(abs(focused.midX - Self.area.midX) < 1.0)
    }

    @Test func togglingRetargetsTheViewportRatherThanTheSet() throws {
        // A take that changed its columns under the toggle would be showing two desktops rather than
        // one setting.
        let off = try Self.state(false, at: 2.9)
        let on = try Self.state(true, at: 2.9)
        #expect(off.scene == on.scene)
    }
}
