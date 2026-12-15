import Foundation
import Testing
@testable import EmiraCore

/// The logical and physical areas agree when the gaps are zero, so a query asking the wrong one fails
/// silently everywhere but here.
@Suite struct OuterGapTests {

    private let w0 = WindowId(1), w1 = WindowId(2), w2 = WindowId(3), w3 = WindowId(4)

    /// A 920×620 content area at (40, 40), with half-width columns at strip 0 · 460 · 920 · 1380: the
    /// third starts exactly at the content area's right edge.
    private func metrics(columnGap: Double = 0, windowGap: Double = 0,
                         gaps: EdgeInsets = EdgeInsets(uniform: 40)) -> LayoutMetrics {
        LayoutMetrics(
            workingArea: Rect(x: 0, y: 0, width: 1000, height: 700),
            widthPresets: PresetCycle([.proportion(0.5)]),
            columnGap: columnGap, windowGap: windowGap, outerGaps: gaps)
    }

    private func fourColumns() -> Layout {
        Layout(columns: (0..<4).map {
            ColumnLayout(id: ColumnId(UInt64($0 + 1)), windowIds: [WindowId(UInt64($0 + 1))])
        })
    }

    @Test func theContentAreaIsTheWorkingAreaInsetByTheGaps() {
        let m = metrics()
        #expect(m.contentArea == Rect(x: 40, y: 40, width: 920, height: 620))
        #expect(m.workingArea == Rect(x: 0, y: 0, width: 1000, height: 700))
    }

    @Test func thePhysicalViewportIsTheLogicalOneOutsetByTheHorizontalGaps() {
        let m = metrics(gaps: EdgeInsets(top: 5, left: 10, bottom: 15, right: 50))
        #expect(m.contentArea == Rect(x: 10, y: 5, width: 940, height: 680))
        let view = m.physicalViewport(at: 300)
        #expect(view.offset == 290)                 // 300 − left gap
        #expect(view.width == 1000)                 // the whole display, gaps included
        // …and it composes with the sweep's widening rather than each shifting on its own.
        #expect(m.physicalViewport(at: 300, widenedBy: 250).width == 1250)
        #expect(m.physicalViewport(at: 300, widenedBy: 250).offset == 290)
    }

    // What "100%" means

    @Test func aProportionResolvesAgainstTheContentWidthNotTheDisplay() {
        let m = metrics()
        let full = ColumnLayout(id: ColumnId(1), windowIds: [w0], widthPreset: 0,
                                widthOverride: .proportion(1.0))
        #expect(Layout(columns: [full]).resolvedWidth(of: full, metrics: m) == 920)
        // Half of the content width, not half of the display.
        let half = ColumnLayout(id: ColumnId(1), windowIds: [w0])
        #expect(Layout(columns: [half]).resolvedWidth(of: half, metrics: m) == 460)
    }

    /// A second definition of "full" would bring `fullscreen` and a 100% preset to rest one outer gap
    /// apart.
    @Test(arguments: [0.0, 20.0, 60.0])
    func fullscreenIsTheContentWidthNotTheDisplayWidth(columnGap: Double) {
        let m = metrics(columnGap: columnGap)        // 1000 wide, 40 pt outer gaps ⇒ 920 of content
        let column = ColumnLayout(id: ColumnId(1), windowIds: [w0], fullscreen: .plain)
        // Whatever `column-gap` is: a lone column pays a gap it also had folded in, so 100% is 100%.
        #expect(Layout(columns: [column]).resolvedWidth(of: column, metrics: m) == 920)
    }

    @Test(arguments: [0.0, 20.0, 60.0])
    func widthsSummingToOneFillTheContentAreaWhateverTheColumnGap(columnGap: Double) {
        let m = metrics(columnGap: columnGap)        // 920 of content at x = 40, on a 1000 display
        let layout = Layout(columns: [
            ColumnLayout(id: ColumnId(1), windowIds: [w0]),
            ColumnLayout(id: ColumnId(2), windowIds: [w1]),
        ])
        let strip = layout.strip(metrics: m)
        #expect(abs(strip.contentWidth - m.contentArea.width) < 1e-9)
        #expect(strip.maxOffset(viewportWidth: m.contentArea.width) == 0)   // nothing to scroll to

        let frames = layout.targetFrames(scrollOffset: 0, metrics: m)
        #expect(frames[w0]?.minX == 40)                                     // flush, content left
        #expect(abs((frames[w1]?.maxX ?? 0) - 960) < 1e-9)                  // flush, content right
        #expect(abs((frames[w1]?.minX ?? 0) - ((frames[w0]?.maxX ?? 0) + columnGap)) < 1e-9)
    }

    @Test(arguments: [0.0, 20.0, 60.0])
    func anUnevenPartitionFillsItToo(columnGap: Double) {
        var m = metrics(columnGap: columnGap)
        m.widthPresets = PresetCycle([.proportion(0.5), .proportion(0.25), .proportion(0.25)])
        let layout = Layout(columns: (0..<3).map {
            ColumnLayout(id: ColumnId(UInt64($0 + 1)), windowIds: [WindowId(UInt64($0 + 1))],
                         widthPreset: $0)
        })
        let strip = layout.strip(metrics: m)
        #expect(abs(strip.contentWidth - m.contentArea.width) < 1e-9)
        #expect(strip.maxOffset(viewportWidth: m.contentArea.width) == 0)
    }

    @Test func aCorrectionCannotWidenAColumnPastTheContentWidth() {
        var m = metrics()
        m.corrections = [w0: SizeCorrection(wanted: Size(width: 460, height: 620),
                                            actual: Size(width: 5000, height: 620))]
        let column = ColumnLayout(id: ColumnId(1), windowIds: [w0])
        #expect(Layout(columns: [column]).resolvedWidth(of: column, metrics: m) == 920)
    }

    // The load-bearing split — tile vs park

    /// Parking it would also pop the dissolve, since `naturalFrames` never parks and draws it in the
    /// margin anyway.
    @Test func aColumnBleedingIntoTheMarginIsTiledNotParked() {
        let layout = fourColumns()
        let m = metrics()
        let frames = layout.targetFrames(scrollOffset: 0, metrics: m)

        #expect(frames[w0] == Rect(x: 40, y: 40, width: 460, height: 620))    // flush with content left
        #expect(frames[w1] == Rect(x: 500, y: 40, width: 460, height: 620))   // flush with content right
        #expect(frames[w2] == Rect(x: 960, y: 40, width: 460, height: 620))   // 40 pt into the margin
        #expect(layout.visibleWindowIds(scrollOffset: 0, metrics: m) == [w0, w1, w2])

        // And the counterfactual, so the assertion above isn't vacuous: asked of the *logical*
        // viewport, the same strip answers without col2.
        let strip = layout.strip(metrics: m)
        #expect(strip.visibleColumnIndices(viewportWidth: m.contentArea.width, offset: 0) == [0, 1])
        #expect(strip.visibleColumnIndices(viewportWidth: 1000, offset: -40) == [0, 1, 2])
    }

    @Test func aColumnPastTheDisplayEdgeStillParks() {
        let m = metrics()
        let frames = fourColumns().targetFrames(scrollOffset: 0, metrics: m)
        // col3 sits at strip 1380 — its natural frame would be x = 1420; it is at its nub instead.
        #expect(frames[w3] == Rect(x: 999, y: 660, width: 460, height: 620))
        #expect(!fourColumns().visibleWindowIds(scrollOffset: 0, metrics: m).contains(w3))
    }

    @Test func parkNubsHugThePhysicalCornerNotTheContentEdge() {
        let m = metrics()
        // Scroll far right so col0 parks at ordinal 0.
        let frames = fourColumns().targetFrames(scrollOffset: 1380, metrics: m)
        #expect(frames[w0] == Rect(x: 999, y: 660, width: 460, height: 620))   // 1000 − 1, 700 − 40
    }

    // The other side of the split — scroll math frames against the logical viewport

    @Test func revealFramesAColumnAgainstTheContentEdge() {
        let layout = fourColumns()
        let m = metrics()
        let offset = layout.scrollOffsetToReveal(window: w2, from: 0, metrics: m)
        #expect(offset == 460)

        // One offset, both halves of the design at once: col2 revealed flush with the content's right
        // edge, and col3 bleeding into the margin behind it.
        let frames = layout.targetFrames(scrollOffset: offset ?? 0, metrics: m)
        #expect(frames[w1] == Rect(x: 40, y: 40, width: 460, height: 620))    // flush, content left
        #expect(frames[w2] == Rect(x: 500, y: 40, width: 460, height: 620))   // flush, content right
        #expect(frames[w3] == Rect(x: 960, y: 40, width: 460, height: 620))   // into the margin
        // …and col0 is the same rule on the other side: scrolled off the *content* area but still
        // bleeding 40 pt into the left margin, so it is tiled there rather than parked.
        #expect(frames[w0] == Rect(x: -420, y: 40, width: 460, height: 620))
    }

    @Test func centerAndClampFrameAgainstTheContentWidth() {
        let layout = fourColumns()
        let m = metrics()
        // col2 spans strip [920, 1380); centered in a 920-wide viewport → 920 + 230 − 460.
        #expect(layout.scrollOffsetToCenter(window: w2, metrics: m) == 690)
        // Content run is 4 × 460 = 1840 wide; the last offset showing strip everywhere is 1840 − 920.
        #expect(layout.clampScrollOffset(99_999, metrics: m) == 920)
    }

    // The rule that tells a user how to pick the numbers

    @Test(arguments: [0.0, 20.0, 40.0, 60.0])
    func aNeighbourBleedsAtRestExactlyWhenTheOuterGapExceedsTheColumnGap(columnGap: Double) {
        let layout = fourColumns()
        let m = metrics(columnGap: columnGap)
        let offset = layout.scrollOffsetToReveal(window: w2, from: 0, metrics: m) ?? 0
        let visible = layout.visibleWindowIds(scrollOffset: offset, metrics: m)

        // col2 lands flush with the content's right edge whatever the gap is.
        let frames = layout.targetFrames(scrollOffset: offset, metrics: m)
        #expect(frames[w2]?.maxX == 960)
        // col3's left edge is one column-gap past it; the display ends 40 pt (the outer gap) past that.
        #expect(visible.contains(w3) == (columnGap < 40))
        if columnGap < 40 { #expect(frames[w3]?.minX == 960 + columnGap) }
    }

    @Test func verticalGapsShortenTheColumnAndPushItDown() {
        let m = metrics(windowGap: 20, gaps: EdgeInsets(top: 10, left: 0, bottom: 30, right: 0))
        let layout = Layout(columns: [ColumnLayout(id: ColumnId(1), windowIds: [w0, w1])])
        let frames = layout.targetFrames(scrollOffset: 0, metrics: m)
        // Content height = 700 − 10 − 30 = 660; two windows split (660 − 20) / 2 = 320.
        #expect(frames[w0] == Rect(x: 0, y: 10, width: 500, height: 320))
        #expect(frames[w1] == Rect(x: 0, y: 350, width: 500, height: 320))    // 10 + 320 + 20
    }

    @Test func horizontalGapsCanBeAsymmetric() {
        let m = metrics(gaps: EdgeInsets(top: 0, left: 10, bottom: 0, right: 50))
        // Content is 1000 − 60 = 940 wide at x = 10; a half-width column is 470.
        #expect(m.contentArea == Rect(x: 10, y: 0, width: 940, height: 700))
        let layout = Layout(columns: [ColumnLayout(id: ColumnId(1), windowIds: [w0])])
        #expect(layout.targetFrames(scrollOffset: 0, metrics: m)[w0]
                == Rect(x: 10, y: 0, width: 470, height: 700))
    }

    // Nothing changes at zero

    /// So the rest of the suite, written without gaps, stands as the guard.
    @Test func zeroGapsLeaveEveryQueryUnchanged() {
        let layout = fourColumns()
        let plain = LayoutMetrics(workingArea: Rect(x: 0, y: 0, width: 1000, height: 700),
                                  widthPresets: PresetCycle([.proportion(0.5)]))
        var zeroed = plain
        zeroed.outerGaps = .zero
        #expect(zeroed.contentArea == plain.workingArea)
        #expect(layout.targetFrames(scrollOffset: 300, metrics: zeroed)
                == layout.targetFrames(scrollOffset: 300, metrics: plain))
        #expect(layout.sweptWindowIds(from: 0, to: 900, metrics: zeroed)
                == layout.sweptWindowIds(from: 0, to: 900, metrics: plain))
    }

    @Test func theSweptScopeCoversEveryWindowTheMarginMakesVisible() {
        let layout = fourColumns()
        let m = metrics()
        let swept = Set(layout.sweptWindowIds(from: 0, to: 460, metrics: m))
        for offset in stride(from: 0.0, through: 460.0, by: 20.0) {
            for id in layout.visibleWindowIds(scrollOffset: offset, metrics: m) {
                #expect(swept.contains(id), "\(id) is on screen at offset \(offset) with no layer")
            }
        }
    }
}
